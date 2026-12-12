(* Procs: the processes at work, as top and htop show them. The numbers
   are the kernel's (system call 38, Mynos.process_stats), as
   sysmonitor's: a process's CPU is the clock's ticks that found it
   running, so a share over one second is good to a few per cent; its
   memory counts pages it shares (copy-on-write after a fork) as its own.
   MyNOS runs on several processors (x86-64, the Pis): each one's load is
   the time it spent outside its idle thread (the kernel's counters, in
   cycles: Cpus, mynos-vva4), the total their average; a process whose
   threads run on several at once can pass 100%. *)

type row = {
  pid : int;
  ppid : int;
  pname : string;
  cpu : float;          (* % of one processor in the last interval *)
  mem_kb : int;
  threads : int;
  faults : float;       (* page faults a second *)
  driver : bool;        (* the io privilege *)
  services : string;    (* the names it registered, sorted *)
}

(* one sample: the kernel's statistics (its clock, its memory), each
   process with its statistics, and the processors' idle times *)
type sample = {
  k : Mynos.process_stats;
  procs : (Mynos.process * Mynos.process_stats) list;
  cpus : Cpus.times;
}

let sample () =
  let cpus = Cpus.times () in
  let k = Mynos.process_stats 0 in
  let procs = List.filter_map (fun (p : Mynos.process) ->
      if p.p_pid = 0 then None
      else match Mynos.process_stats p.p_pid with
        | s -> Some (p, s)
        | exception Mynos.Error _ -> None)
      (* each shown as its main thread names it: the command a program of
         many runs (mynos-32ji) *)
      (List.map (fun p -> { p with Mynos.name = Thread_info.shown_name p }) (Mynos.processes ())) in
  { k; procs; cpus }

(* the load between two samples: all the processors' (their average) and
   each one's, 0-100 *)
type load = { busy : float; each : float array }

(* between two samples: the processors' load, and the rows, in the
   kernel's order *)
let rows ?(services = false) { k = k0; procs = before; cpus = c0 } { k = k1; procs = now; cpus = c1 } =
  let dt = max 1 (k1.clock_ticks - k0.clock_ticks) in
  let faults (s : Mynos.process_stats) = s.faults_alloc + s.faults_cow in
  let names = if services then (try Mynos.registered () with _ -> []) else [] in
  let rs = List.map (fun ((p : Mynos.process), (s : Mynos.process_stats)) ->
      let c0, f0 = match List.find_opt (fun ((q : Mynos.process), _) -> q.p_pid = p.p_pid) before with
        | Some (_, (b : Mynos.process_stats)) -> (b.cpu_ticks, faults b)
        | None -> (s.cpu_ticks, faults s) in
      { pid = p.p_pid; ppid = p.parent; pname = p.name;
        cpu = 100. *. float (s.cpu_ticks - c0) /. float dt;
        mem_kb = s.resident * 4; threads = s.s_threads;
        faults = float (faults s - f0) *. 100. /. float dt;
        driver = p.p_io;
        services = String.concat " " (List.sort compare (List.filter_map
            (fun (n, _, o) -> if o = p.p_pid then Some n else None) names)) }) now in
  let each = Cpus.busy c0 c1 in
  let n = Array.length each in
  let busy = if n = 0 then 0. else Array.fold_left (+.) 0. each /. float n in
  ({ busy; each }, rs)

(* the memory, in KB: the RAM, and how much of it is in use *)
let memory (k : Mynos.process_stats) =
  let total = k.resident * 4 and free = (Mynos.stats ()).free_pages * 4 in
  (total, total - free)

(* seconds since boot, as 1:02:03 *)
let uptime (k : Mynos.process_stats) =
  let up = k.clock_ticks / 100 in
  Printf.sprintf "%d:%02d:%02d" (up / 3600) (up / 60 mod 60) (up mod 60)

(* the busiest first *)
let by_cpu a b = compare (b.cpu, b.mem_kb, a.pid) (a.cpu, a.mem_kb, b.pid)
