(* procfs: the processes as files, /proc (mynos-7wqy.9), for the Unix
   programs that read them (BusyBox's ps, top, pidof, free,
   start-stop-daemon; MyNOX):

     /proc/PID/stat       as Linux's (proc(5)): pid (comm) state ppid pgrp
                          session tty tpgid flags minflt cminflt majflt
                          cmajflt utime stime ... num_threads ... vsize rss
     /proc/PID/status     the same as "Name: value" lines
     /proc/PID/comm       the name (its main thread's, as top shows it)
     /proc/PID/cmdline    its arguments, each ended by a NUL, as it was
                          started (spawn, exec; the kernel's copy, its
                          first 4 KB: MYNOS_EXEC_ARGS)
     /proc/self           a symbolic link to the caller's PID
     /proc/uptime, meminfo, stat, loadavg, mounts

   Over what the kernel tells anyone (Mynos.processes, process_stats,
   the groups) and the arguments, which it tells anyone too but a confined
   program (an agent's task): of its own namespace's processes only. The
   kernel decides by the caller, so procfs asks as the caller would
   (the caller's ns, checked here as the kernel checks it). No
   environment, no files. /proc/PID/exe is not here: libmynos answers /proc/self/exe
   itself, and another program's is not told (as Linux's to whoever may
   not see it). A confined caller (an agent's task) gets no mounts:
   procfs's table is not its own.

   Read-only; a file's contents are made when it is opened. *)

let log m = Mynos.log ("procfs: " ^ m)

external args_raw : int -> string = "caml_mynos_args"
external args_kept : unit -> int = "caml_mynos_args_kept"
external namespace_raw : int -> int -> int -> int = "caml_mynos_namespace"
let ns_of pid = namespace_raw 0 pid 0                  (* MYNOS_NS_OF *)
let confined pid = namespace_raw 5 pid 0 > 0           (* MYNOS_NS_CONFINED *)
external group_raw : int -> int -> int -> int = "caml_mynos_group"
let group pid = group_raw 0 pid 0
let session pid = group_raw 1 pid 0

(* ---- the load average: the processors' busy share, sampled every 5 s
   and damped over 1, 5 and 15 minutes as Linux's (the kernel counts no
   queue of threads waiting: a processor kept busy is one of load) ---- *)

let load = [| 0.; 0.; 0. |]
let load_lock = Mutex.create ()

let sampler () =
  let decay = Array.map (fun m -> exp (-5. /. (60. *. m))) [| 1.; 5.; 15. |] in
  let last = ref (try Some (Cpus.times ()) with _ -> None) in
  while true do
    Thread.delay 5.;
    match !last, (try Some (Cpus.times ()) with _ -> None) with
    | Some a, Some b ->
      let busy = Array.fold_left (fun s x -> s +. x /. 100.) 0. (Cpus.busy a b) in
      Mutex.protect load_lock (fun () ->
          Array.iteri (fun i d -> load.(i) <- load.(i) *. d +. busy *. (1. -. d)) decay);
      last := Some b
    | _, now -> last := now
  done

(* ---- the files ---- *)

let page_kb = 4

let processes () =
  List.filter (fun (p : Mynos.process) -> p.p_pid > 0) (try Mynos.processes () with Mynos.Error _ -> [])

let find pid = List.find_opt (fun (p : Mynos.process) -> p.p_pid = pid) (processes ())

let comm (p : Mynos.process) =
  let n = Thread_info.shown_name p in
  if String.length n > 15 then String.sub n 0 15 else n

(* T: stopped (MYNOS_PROC_STOPPED); else S, as most of Linux's are: the
   kernel does not say whether one is running right now *)
let state pid = if Mynos.process_flags pid land 0x400 <> 0 then 'T' else 'S'

let stat_line (p : Mynos.process) =
  let s = Mynos.process_stats p.p_pid in
  Printf.sprintf "%d (%s) %c %d %d %d 0 -1 %d %d 0 0 0 %d 0 0 0 20 0 %d 0 0 %d %d\n"
    p.p_pid (comm p) (state p.p_pid) p.parent (group p.p_pid) (session p.p_pid)
    (if p.p_io then 0x200000 else 0)            (* (Linux's PF_KTHREAD-ish: a driver) *)
    (s.faults_alloc + s.faults_cow) s.cpu_ticks s.s_threads
    (s.resident * page_kb * 1024) s.resident

let status (p : Mynos.process) =
  let s = Mynos.process_stats p.p_pid in
  let st = state p.p_pid in
  let id = Identity.of_pid p.p_pid in
  let u = max 0 id.user in
  Printf.sprintf "Name:\t%s\nState:\t%c (%s)\nTgid:\t%d\nPid:\t%d\nPPid:\t%d\n\
                  Uid:\t%d\t%d\t%d\t%d\nGid:\t%d\t%d\t%d\t%d\nGroups:\t%s\nVmRSS:\t%d kB\nThreads:\t%d\n"
    (comm p) st (if st = 'T' then "stopped" else "sleeping") p.p_pid p.p_pid p.parent
    u u u u u u u u (String.concat " " (List.map string_of_int id.groups))
    (s.resident * page_kb) s.s_threads

let uptime () =
  let k = Mynos.process_stats 0 in
  let cpus = try Array.length (Cpus.times ()).idle with _ -> 1 in
  (* idle: the kernel's ticks (pid 0's CPU is the idle time), all processors' *)
  Printf.sprintf "%.2f %.2f\n" (Mynos.uptime ()) (float (k.cpu_ticks * max 1 cpus) /. 100.)

let meminfo () =
  let k = Mynos.process_stats 0 and s = Mynos.stats () in
  let total = k.resident * page_kb and free = s.free_pages * page_kb in
  Printf.sprintf "MemTotal:%13d kB\nMemFree:%14d kB\nMemAvailable:%9d kB\nBuffers:%14d kB\n\
                  Cached:%15d kB\nSwapTotal:%12d kB\nSwapFree:%13d kB\n\
                  KernelArgs:%11d kB\n"
    total free free 0 0 0 0 ((args_kept () + 1023) / 1024)

(* cpu lines in the clock's ticks (100 a second), each processor's time
   split into busy (as user) and idle by the kernel's cycle counters *)
let stat () =
  let k = Mynos.process_stats 0 in
  let ticks = float k.clock_ticks in
  let each = match Cpus.times () with
    | t when t.cycles > 0. ->
      Array.map (fun idle -> let i = ticks *. min 1. (idle /. t.cycles) in (ticks -. i, i)) t.idle
    | _ | exception _ -> [| (0., ticks) |] in
  let line name (busy, idle) = Printf.sprintf "%s %.0f 0 0 %.0f 0 0 0 0 0 0\n" name busy idle in
  let sum = Array.fold_left (fun (b, i) (b', i') -> (b +. b', i +. i')) (0., 0.) each in
  let ps = processes () in
  String.concat "" (line "cpu " sum :: Array.to_list (Array.mapi (fun n x -> line (Printf.sprintf "cpu%d" n) x) each))
  ^ Printf.sprintf "btime %.0f\nprocesses %d\nprocs_running 1\nprocs_blocked 0\n"
    (Mynos.time () -. Mynos.uptime ())
    (List.fold_left (fun m (p : Mynos.process) -> max m p.p_pid) 0 ps)

let loadavg () =
  let l = Mutex.protect load_lock (fun () -> Array.copy load) in
  let ps = processes () in
  Printf.sprintf "%.2f %.2f %.2f 1/%d %d\n" l.(0) l.(1) l.(2)
    (List.fold_left (fun n (p : Mynos.process) -> n + p.threads) 0 ps)
    (List.fold_left (fun m (p : Mynos.process) -> max m p.p_pid) 0 ps)

let mounts (caller : Ipc.caller) =
  if Fsguard.confined caller.pid ~service:"procfs" then Fs.fail Fs.not_found;
  String.concat "" (List.map (fun (e : Mount.entry) ->
      Printf.sprintf "%s %s %s %s 0 0\n"
        (if e.root = "" then e.service else e.service ^ ":" ^ e.root)
        (if e.path = "" then "/" else e.path) e.service (if e.ro then "ro" else "rw"))
      (try Mount.call Mount.List with _ -> []))

(* the arguments, as the caller may have them: procfs is not confined, so
   it holds a confined caller to its namespace itself, as the kernel would
   hold the caller (MYNOS_EXEC_ARGS) *)
let args_for (caller : Ipc.caller) (p : Mynos.process) =
  if p.p_pid <> caller.pid && confined caller.pid && ns_of p.p_pid <> ns_of caller.pid then ""
  else try args_raw p.p_pid with Mynos.Error _ -> ""

let top_files = [ "uptime"; "meminfo"; "stat"; "loadavg"; "mounts" ]
let pid_files = [ "stat"; "status"; "comm"; "cmdline" ]

let top_file caller = function
  | "uptime" -> uptime () | "meminfo" -> meminfo () | "stat" -> stat ()
  | "loadavg" -> loadavg () | "mounts" -> mounts caller
  | _ -> Fs.fail Fs.not_found

(* ---- /proc/net: netd's interfaces (net/1's interfaces, mynos-7wqy.16)
   as Linux's files, for ifconfig and route: the counters netd's (lo's 0),
   errors and the rest 0 ---- *)

let interfaces () = try Net.call (Net.connect ()) Net.Interfaces with _ -> []

let net_dev () =
  "Inter-|   Receive                                                |  Transmit\n\
  \ face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n"
  ^ String.concat "" (List.map (fun (i : Net.iface) ->
      Printf.sprintf "%6s: %7.0f %7.0f    0    0    0     0          0         0 %8.0f %7.0f    0    0    0     0       0          0\n"
        i.name i.rx_bytes i.rx_packets i.tx_bytes i.tx_packets) (interfaces ()))

(* an address as /proc/net/route writes it: its four bytes backwards, in
   hexadecimal (10.0.2.2: 0202000A) *)
let hex_addr a =
  match List.map int_of_string_opt (String.split_on_char '.' a) with
  | [ Some b0; Some b1; Some b2; Some b3 ] -> Printf.sprintf "%02X%02X%02X%02X" b3 b2 b1 b0
  | _ -> "00000000"

let net_route () =
  let and_mask a m = match List.map int_of_string_opt (String.split_on_char '.' a),
                           List.map int_of_string_opt (String.split_on_char '.' m) with
    | [ Some a0; Some a1; Some a2; Some a3 ], [ Some m0; Some m1; Some m2; Some m3 ] ->
      Printf.sprintf "%d.%d.%d.%d" (a0 land m0) (a1 land m1) (a2 land m2) (a3 land m3)
    | _ -> "0.0.0.0" in
  let line name dest gw flags mask =
    Printf.sprintf "%s\t%s\t%s\t%04X\t0\t0\t0\t%s\t0\t0\t0\n" name (hex_addr dest) (hex_addr gw) flags (hex_addr mask) in
  "Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n"
  ^ String.concat "" (List.concat_map (fun (i : Net.iface) ->
      if i.name = "lo" || i.inet = "0.0.0.0" then []
      else
        (* the default route through the gateway (UP, GATEWAY), then the
           interface's own network (UP) *)
        (if i.gw <> "0.0.0.0" then [ line i.name "0.0.0.0" i.gw 0x3 "0.0.0.0" ] else [])
        @ [ line i.name (and_mask i.inet i.mask) "0.0.0.0" 0x1 i.mask ]) (interfaces ()))

let net_files = [ "dev"; "route" ]

let pid_file caller p = function
  | "stat" -> stat_line p | "status" -> status p | "comm" -> comm p ^ "\n"
  | "cmdline" -> args_for caller p
  | _ -> Fs.fail Fs.not_found

(* ---- paths ---- *)

type node = Root | Top of string | Pid of Mynos.process | In of Mynos.process * string
          | Netdir | Netfile of string

let pid_of s = match int_of_string_opt s with Some n when n > 0 && string_of_int n = s -> Some n | _ -> None

(* where a path is; "self" is a symbolic link (to the caller's PID), the
   caller's to follow (Fs.link): followed unless ~follow:false and it is
   the last *)
let node ?(follow = true) (caller : Ipc.caller) path =
  match String.split_on_char '/' (Mount.clean path) with
  | [ "" ] -> Root
  | "self" :: rest when follow || rest <> [] -> Fs.fail_link 4 (string_of_int caller.pid)
  | [ "self" ] -> Top "self"
  | [ name ] when List.mem name top_files -> Top name
  | [ "net" ] -> Netdir
  | [ "net"; f ] when List.mem f net_files -> Netfile f
  | [ n ] -> (match Option.bind (pid_of n) find with Some p -> Pid p | None -> Fs.fail Fs.not_found)
  | [ n; f ] ->
    (match Option.bind (pid_of n) find with
     | Some p when List.mem f pid_files -> In (p, f)
     | Some _ -> Fs.fail Fs.not_found
     | None -> Fs.fail (if List.mem n top_files then Fs.not_dir else Fs.not_found))
  | _ -> Fs.fail Fs.not_found

let info_of caller = function
  | Root | Pid _ | Netdir ->
    { Fs.mode = 0o040555; uid = 0; gid = 0; size = 0.; links = 2; ino = 0;
      atime = 0.; mtime = 0.; ctime = 0. }
  | Top "self" ->
    { Fs.mode = 0o120777; uid = 0; gid = 0; size = float (String.length (string_of_int caller.Ipc.pid));
      links = 1; ino = 0; atime = 0.; mtime = 0.; ctime = 0. }
  | Top _ | In _ | Netfile _ ->
    { Fs.mode = 0o100444; uid = 0; gid = 0; size = 0.; links = 1; ino = 0;
      atime = 0.; mtime = 0.; ctime = 0. }

let contents caller = function
  | Root | Pid _ | Netdir -> Fs.fail Fs.is_dir
  | Netfile "dev" -> net_dev ()
  | Netfile _ -> net_route ()
  | Top "self" -> Fs.fail Fs.invalid
  | Top name -> top_file caller name
  | In (p, f) -> (try pid_file caller p f with Mynos.Error _ -> Fs.fail Fs.not_found)

(* ---- the service ---- *)

let files : (int, int * Fs.info * string * int ref) Hashtbl.t = Hashtbl.create 8   (* fd: owner, what, data, pos *)
let next = ref 3
let lock = Mutex.create ()

let file (caller : Ipc.caller) fd =
  match Mutex.protect lock (fun () -> Hashtbl.find_opt files fd) with
  | Some (owner, i, d, pos) when owner = caller.pid -> (i, d, pos)
  | _ -> Fs.fail Fs.not_open

(* the open files of processes that ended: let go when another opens *)
let forget_ended () =
  let live = List.map (fun (p : Mynos.process) -> p.p_pid) (processes ()) in
  Hashtbl.filter_map_inplace (fun _ ((owner, _, _, _) as f) -> if List.mem owner live then Some f else None) files

let handle = { Fs.handle = fun (type a) (caller : Ipc.caller) (r : a Fs.request) : a ->
    match r with
    | Fs.Open (path, flags) ->
      if flags land Fs.(o_write lor o_creat lor o_trunc lor o_append) <> 0 then Fs.fail Fs.read_only;
      let n = node caller path in
      let d = match n with Root | Pid _ | Netdir -> "" | n -> contents caller n in
      Mutex.protect lock (fun () ->
          if Hashtbl.length files > 64 then forget_ended ();
          let fd = !next in
          incr next;
          Hashtbl.replace files fd (caller.pid, info_of caller n, d, ref 0);
          fd)
    | Fs.Close fd -> ignore (file caller fd); Mutex.protect lock (fun () -> Hashtbl.remove files fd)
    | Fs.Read (fd, n) ->
      let _, d, pos = file caller fd in
      let k = max 0 (min (min n Fs.io_max) (String.length d - !pos)) in
      let s = String.sub d !pos k in
      pos := !pos + k; s
    | Fs.Seek (fd, off, whence) ->
      let _, d, pos = file caller fd in
      let p = match whence with 0 -> off | 1 -> !pos + off | 2 -> String.length d + off
                              | _ -> Fs.fail Fs.invalid in
      if p < 0 then Fs.fail Fs.invalid;
      pos := p; p
    | Fs.List path ->
      (match node caller path with
       | Root ->
         ("net", -1) :: List.map (fun n -> (n, 0)) ("self" :: top_files)
         @ List.map (fun (p : Mynos.process) -> (string_of_int p.p_pid, -1)) (processes ())
       | Pid _ -> List.map (fun n -> (n, 0)) pid_files
       | Netdir -> List.map (fun n -> (n, 0)) net_files
       | _ -> Fs.fail Fs.not_dir)
    | Fs.Stat (path, follow) -> info_of caller (node ~follow caller path)
    | Fs.Fstat fd -> let i, _, _ = file caller fd in i
    | Fs.Readlink path ->
      (match node ~follow:false caller path with
       | Top "self" -> string_of_int caller.pid
       | _ -> Fs.fail Fs.invalid)
    | Fs.Write _ | Fs.Remove _ | Fs.Mkdir _ | Fs.Rmdir _ | Fs.Rename _ | Fs.Truncate _
    | Fs.Set _ | Fs.Link _ | Fs.Symlink _ ->
      Fs.fail Fs.read_only
    | Fs.Ready fd -> ignore (file caller fd); Fs.can_read
    | Fs.Wait _ | Fs.Share _ | Fs.Take _ | Fs.Lock _ | Fs.Identity _ | Fs.Lend _ | Fs.Lent _ | Fs.Finish | Fs.Access _ -> Fs.fail Fs.invalid
    | Fs.Space -> (0, 0) }

let () =
  ignore (Thread.create sampler ());
  log "service fs/1 as procfs: /proc, the processes as files";
  Fs.serve "procfs" handle
