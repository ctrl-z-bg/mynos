(* htop [-d SECS] [-s COLUMN] [-t]: top in a whole screen that you move
   around in. Above, each processor's load and the memory as bars, the
   processes and threads, how long MyNOS has been up; below, a table of
   the processes that scrolls, a selected one, sorted by a column or as
   the tree of who started whom; a process can be searched for, the
   table filtered by name, the selected process ended (as sysmonitor's
   End process). It redraws every SECS seconds (1), and at each key.

   Keys are letters, since MyNOS's console has no function keys: the
   arrows, Page Up and Down, Home and End move; P M N T sort by CPU,
   memory, pid, threads, > the next column, I the other way round; t the
   tree; / a search, n the next match; \ a filter; k ends the selected
   process (y to confirm); h or ? the help; q quits.

   It works on MyNOS's console, in a terminal window and through ssh;
   with its output going to a file, it says to use top -b. The numbers:
   Procs. *)

open Util
open Procs

type column = Cpu | Mem | Pid | Threads | Name

let columns = [ Cpu; Mem; Pid; Threads; Name ]
let column_name = function
  | Cpu -> "cpu" | Mem -> "mem" | Pid -> "pid" | Threads -> "threads" | Name -> "name"

let compare_by col =
  match col with
  | Cpu -> by_cpu
  | Mem -> fun a b -> compare (b.mem_kb, b.cpu, a.pid) (a.mem_kb, a.cpu, b.pid)
  | Pid -> fun a b -> compare a.pid b.pid
  | Threads -> fun a b -> compare (b.threads, b.cpu, a.pid) (a.threads, a.cpu, b.pid)
  | Name -> fun a b -> compare (String.lowercase_ascii a.pname, a.pid)
                                  (String.lowercase_ascii b.pname, b.pid)

type mode =
  | Table
  | Search of string            (* typing what to look for *)
  | Filter of string            (* typing the filter *)
  | Confirm of int * string     (* end this process? *)
  | Help

type state = {
  mutable rows : (row * string) list;   (* as shown: each with its tree prefix *)
  mutable all : row list;
  mutable load : load;
  mutable k : Mynos.process_stats;
  mutable selected : int;               (* a pid; -1: the first row *)
  mutable top : int;                    (* the first row on the screen *)
  mutable sort : column;
  mutable reverse : bool;
  mutable tree : bool;
  mutable search : string;
  mutable filter : string;
  mutable mode : mode;
  mutable message : string;
}

(* {1 What is shown} *)

let contains hay needle =
  let hay = String.lowercase_ascii hay and needle = String.lowercase_ascii needle in
  let n = String.length needle and h = String.length hay in
  let rec at i = i + n <= h && (String.sub hay i n = needle || at (i + 1)) in
  n = 0 || at 0

let matches st r = contains r.pname st.filter || contains r.services st.filter

(* the rows in order: sorted, or as a tree (children under their parent,
   sorted among themselves), with the filter applied *)
let arrange st =
  let cmp a b = let c = compare_by st.sort a b in if st.reverse then -c else c in
  let rs = List.filter (matches st) st.all in
  if not st.tree || st.filter <> "" then
    List.map (fun r -> (r, "")) (List.sort cmp rs)
  else begin
    let pids = Hashtbl.create 64 in
    List.iter (fun r -> Hashtbl.replace pids r.pid ()) rs;
    let children p = List.sort cmp (List.filter (fun r -> r.ppid = p && r.pid <> p) rs) in
    let roots = List.sort cmp (List.filter (fun r -> not (Hashtbl.mem pids r.ppid) || r.ppid = r.pid) rs) in
    let rec walk indent last_of acc = function
      | [] -> acc
      | r :: rest ->
        let last = rest = [] in
        let mark = if last_of = None then "" else if last then "`- " else "|- " in
        let acc = (r, indent ^ mark) :: acc in
        let indent' = match last_of with
          | None -> ""
          | Some _ -> indent ^ (if last then "   " else "|  ") in
        let acc = walk indent' (Some ()) acc (children r.pid) in
        walk indent last_of acc rest in
    List.rev (walk "" None [] roots)
  end

let refresh st prev =
  let now = sample () in
  let load, rs = Procs.rows ~services:true !prev now in
  prev := now;
  st.k <- now.k;
  st.load <- load;
  st.all <- rs;
  st.rows <- arrange st

(* the selected row's index (the first if its process has gone) *)
let index st =
  let rec go i = function
    | [] -> 0
    | (r, _) :: rest -> if r.pid = st.selected then i else go (i + 1) rest in
  go 0 st.rows

let select_index st i =
  let n = List.length st.rows in
  if n > 0 then begin
    let i = max 0 (min (n - 1) i) in
    st.selected <- (fst (List.nth st.rows i)).pid
  end

(* the next row from the selected one (or the first) whose name has the
   search in it *)
let find_next st ~from_next =
  let n = List.length st.rows in
  let start = index st + (if from_next then 1 else 0) in
  let rec go k =
    if k >= n then false
    else
      let i = (start + k) mod n in
      let r, _ = List.nth st.rows i in
      if contains r.pname st.search then (select_index st i; true) else go (k + 1) in
  st.search <> "" && n > 0 && go 0

(* {1 Drawing} *)

let esc = "\027["
let reset = esc ^ "0m"
let colour c s = esc ^ c ^ "m" ^ s ^ reset

(* s cut or padded to w columns (the names are ASCII) *)
let fit w s =
  let n = String.length s in
  if w <= 0 then "" else if n >= w then String.sub s 0 w else s ^ String.make (w - n) ' '

let human_kb kb =
  if kb < 100_000 then Printf.sprintf "%dK" kb
  else if kb < 10_000_000 then Printf.sprintf "%dM" (kb / 1024)
  else Printf.sprintf "%.1fG" (float kb /. 1048576.)

(* a meter: LABEL[||||||      text] in w columns, filled to share (0-1) *)
let meter w label share text col =
  let inner = max 4 (w - String.length label - 2) in
  let text = fit (min inner (String.length text)) text in
  let bars = int_of_float (Float.round (share *. float inner)) in
  let bars = max 0 (min (inner - String.length text) bars) in
  let gap = inner - bars - String.length text in
  colour "36;1" label ^ "[" ^ colour col (String.make bars '|') ^ String.make gap ' '
  ^ colour "1" text ^ "]"

(* the processors' meters, as Linux's htop: one, CPU; several, one each
   (0, 1, ...), in two columns from three on, the first half on the left *)
let cpu_meters st cols =
  let each = st.load.each in
  let n = Array.length each in
  let m w i = meter w (Printf.sprintf "%2d" i) (each.(i) /. 100.)
      (Printf.sprintf "%.1f%%" each.(i)) "32" in
  if n <= 1 then [ meter cols "CPU" (st.load.busy /. 100.) (Printf.sprintf "%.1f%%" st.load.busy) "32" ]
  else if n = 2 then [ m cols 0; m cols 1 ]
  else begin
    let left = (n + 1) / 2 and w = (cols - 1) / 2 in
    List.init left (fun r ->
        m w r ^ (if r + left < n then " " ^ m w (r + left) else ""))
  end

let header st cols =
  let total, used = memory st.k in
  let threads = List.fold_left (fun n r -> n + r.threads) 0 st.all in
  cpu_meters st cols @
  [ meter cols "Mem" (float used /. float (max 1 total))
      (Printf.sprintf "%d/%dM" (used / 1024) (total / 1024)) "33";
    Printf.sprintf "%s %d, %s %d; %s %s"
      (colour "36;1" "Processes:") (List.length st.all)
      (colour "36;1" "threads:") threads
      (colour "36;1" "up") (uptime st.k) ]

let titles = "  PID  PPID  %CPU    MEM  THR  FLT/s  NAME"

let line_of (r, prefix) =
  Printf.sprintf "%5d %5d %5.1f %6s %4d %6.0f  %s%s%s%s" r.pid r.ppid r.cpu
    (human_kb r.mem_kb) r.threads r.faults prefix r.pname
    (if r.driver then " [driver]" else "")
    (if r.services = "" then "" else "  (" ^ r.services ^ ")")

let keys_line st =
  let k key label = colour "30;46" key ^ " " ^ label in
  match st.mode with
  | Search s -> colour "30;43" "Search:" ^ " " ^ s ^ "_   (Enter keeps it, Esc cancels)"
  | Filter s -> colour "30;43" "Filter:" ^ " " ^ s ^ "_   (Enter keeps it, Esc clears)"
  | Confirm (pid, name) ->
    colour "30;41" (Printf.sprintf "End %s (%d)?" name pid) ^ " y yes, any other key no"
  | Help -> k "q" "back"
  | Table ->
    if st.message <> "" then st.message
    else
      String.concat " " [ k "h" "help"; k "/" "search"; k "\\" "filter"; k "t" "tree";
                          k ">" ("sort:" ^ column_name st.sort); k "k" "end"; k "q" "quit" ]
      ^ (if st.filter <> "" then "  " ^ colour "33" ("filter: " ^ st.filter) else "")

let help = [
  "htop: the processes at work, as top, in a screen you move around in.";
  "";
  "  Up, Down, Page Up, Page Down, Home, End   move the selection";
  "  P  M  N  T     sort by CPU, memory, pid, threads (again: the other way)";
  "  >  <           the next or the previous column to sort by; I reverses";
  "  t              the tree: each process under the one that started it";
  "  /  n           search for a name; n finds the next one";
  "  \\              filter: only the processes whose name or services match";
  "  k              end the selected process (y to confirm), as kill";
  "  h  ?           this help; q or Esc goes back";
  "  q              quit";
  "";
  "Above, each processor's load (0, 1, ...: its time out of its idle";
  "thread); a process's %CPU is of one processor, so a process whose";
  "threads run on several can pass 100. MEM is its pages in memory";
  "(shared copy-on-write pages too); FLT/s";
  "its page faults a second; in brackets, the services it serves.";
  "The numbers are the kernel's (system call 38), as top's and sysmonitor's.";
]

(* s cut to w columns on the screen: its escape sequences take none *)
let fit_ansi w s =
  let b = Buffer.create (String.length s) in
  let n = String.length s in
  let rec go i seen =
    if i < n then
      if s.[i] = '\027' then begin
        let j = ref (i + 1) in
        while !j < n && not (s.[!j] >= '@' && s.[!j] <= '~' && !j > i + 1) do incr j done;
        Buffer.add_string b (String.sub s i (min n (!j + 1) - i));
        go (!j + 1) seen
      end else if seen < w then (Buffer.add_char b s.[i]; go (i + 1) (seen + 1)) in
  go 0 0;
  Buffer.contents b

let draw st =
  let cols, lines = Console.size () in
  let cols = max 20 cols and lines = max 8 lines in
  let w = cols - 1 in
  let b = Buffer.create 8192 in
  (* each line where it goes, cut, and the rest of it erased: nothing is
     written in the last column, so that nothing scrolls *)
  let put row s = Printf.bprintf b "%s%d;1H%s%s%sK" esc row (fit_ansi w s) reset esc in
  (match st.mode with
   | Help ->
     List.iteri (fun i l -> if i < lines - 1 then put (i + 1) l) help;
     for row = List.length help + 1 to lines - 1 do put row "" done
   | _ ->
     let head = header st w in
     List.iteri (fun i l -> put (i + 1) l) head;
     let first = List.length head + 2 in
     put (first - 1) "";
     put first (colour "30;42" (fit w titles));
     let room = max 1 (lines - first - 1) in
     let sel = index st in
     if sel < st.top then st.top <- sel;
     if sel >= st.top + room then st.top <- sel - room + 1;
     st.top <- max 0 (min st.top (max 0 (List.length st.rows - room)));
     for i = 0 to room - 1 do
       match List.nth_opt st.rows (st.top + i) with
       | Some row ->
         let l = fit w (line_of row) in
         put (first + 1 + i)
           (if st.top + i = sel then colour "30;46" l
            else if (fst row).driver then colour "90" l else l)
       | None -> put (first + 1 + i) ""
     done);
  put lines (keys_line st);
  print_string (Buffer.contents b);
  flush stdout

(* {1 Keys} *)

(* the keys in what one read gave: a sequence (ESC [ ...) or one byte *)
let split_keys s =
  let n = String.length s in
  let rec go i acc =
    if i >= n then List.rev acc
    else if s.[i] = '\027' && i + 1 < n && (s.[i + 1] = '[' || s.[i + 1] = 'O') then begin
      let j = ref (i + 2) in
      while !j < n && not (s.[!j] >= '@' && s.[!j] <= '~') do incr j done;
      let j = min (n - 1) !j in
      go (j + 1) (String.sub s i (j - i + 1) :: acc)
    end else go (i + 1) (String.make 1 s.[i] :: acc) in
  go 0 []

let key secs =
  let buf = Bytes.create 64 in
  Mynos.console_mode ~canon:false ~echo:false ~isig:false ~vmin:0
    ~vtime:(max 1 (min 255 (int_of_float (secs *. 10.)))) ();
  match input stdin buf 0 64 with
  | 0 -> []
  | n -> split_keys (Bytes.sub_string buf 0 n)

let page st =
  let _, lines = Console.size () in
  max 1 (lines - 6 - List.length (cpu_meters st 80))

(* one key; false: quit *)
let handle st k =
  st.message <- "";
  let move d = select_index st (index st + d) in
  let sort_by c =
    if st.sort = c then st.reverse <- not st.reverse else (st.sort <- c; st.reverse <- false);
    st.tree <- false in
  let next_column d =
    let n = List.length columns in
    let rec pos i = function [] -> 0 | c :: r -> if c = st.sort then i else pos (i + 1) r in
    st.sort <- List.nth columns ((pos 0 columns + d + n) mod n);
    st.reverse <- false; st.tree <- false in
  match st.mode, k with
  | Help, _ -> st.mode <- Table; true
  | Confirm (pid, name), "y" | Confirm (pid, name), "Y" ->
    st.mode <- Table;
    (try Mynos.kill pid; st.message <- Printf.sprintf "%s (%d) ended." name pid
     with Mynos.Error (e, _) -> st.message <- Printf.sprintf "%s (%d): %s" name pid e);
    true
  | Confirm _, _ -> st.mode <- Table; st.message <- "Nothing ended."; true
  | (Search s | Filter s), ("\027" | "\003") ->
    (match st.mode with Filter _ -> st.filter <- "" | _ -> st.search <- "");
    ignore s; st.mode <- Table; true
  | (Search _ | Filter _), ("\r" | "\n") ->
    if (match st.mode with Search _ -> true | _ -> false) && st.search <> ""
       && not (find_next st ~from_next:false) then st.message <- "No process named so: " ^ st.search;
    st.mode <- Table; true
  | (Search s | Filter s), ("\127" | "\b") ->
    let s = if s = "" then "" else String.sub s 0 (String.length s - 1) in
    (match st.mode with
     | Search _ -> st.search <- s; st.mode <- Search s; ignore (find_next st ~from_next:false)
     | _ -> st.filter <- s; st.mode <- Filter s; st.rows <- arrange st);
    true
  | (Search s | Filter s), c when String.length c = 1 && c.[0] >= ' ' && c.[0] <= '~' ->
    let s = s ^ c in
    (match st.mode with
     | Search _ -> st.search <- s; st.mode <- Search s; ignore (find_next st ~from_next:false)
     | _ -> st.filter <- s; st.mode <- Filter s; st.rows <- arrange st);
    true
  | (Search _ | Filter _), _ -> true
  | Table, ("q" | "Q" | "\003") -> false
  | Table, "\027" -> if st.filter <> "" then (st.filter <- ""; st.rows <- arrange st); true
  | Table, ("\027[A" | "\027OA") -> move (-1); true
  | Table, ("\027[B" | "\027OB") -> move 1; true
  | Table, "\027[5~" -> move (- page st); true
  | Table, "\027[6~" -> move (page st); true
  | Table, ("\027[H" | "\027[1~" | "\027OH") -> select_index st 0; true
  | Table, ("\027[F" | "\027[4~" | "\027OF") -> select_index st max_int; true
  | Table, "P" -> sort_by Cpu; true
  | Table, "M" -> sort_by Mem; true
  | Table, "N" -> sort_by Pid; true
  | Table, "T" -> sort_by Threads; true
  | Table, ">" -> next_column 1; true
  | Table, "<" -> next_column (-1); true
  | Table, ("I" | "i") -> st.reverse <- not st.reverse; true
  | Table, "t" -> st.tree <- not st.tree; true
  | Table, "/" -> st.search <- ""; st.mode <- Search ""; true
  | Table, "n" ->
    if not (find_next st ~from_next:true) then
      st.message <- (if st.search = "" then "No search: / starts one." else "No other: " ^ st.search);
    true
  | Table, "\\" -> st.mode <- Filter st.filter; true
  | Table, ("k" | "K" | "\027[3~") ->
    (match List.nth_opt st.rows (index st) with
     | Some (r, _) -> st.mode <- Confirm (r.pid, r.pname)
     | None -> ());
    true
  | Table, ("h" | "H" | "?") -> st.mode <- Help; true
  | Table, _ -> true

(* {1 The command} *)

let main () =
  let u = "[-d SECS] [-s cpu|mem|pid|threads|name] [-t]" in
  let set, operands = parse ~flags:"t" ~valued:"ds" ~usage:u "htop" in
  if operands <> [] then usage u;
  let delay = match value set 'd' with
    | None -> 1.
    | Some v -> match float_of_string_opt v with
      | Some d when d >= 0.1 -> d
      | _ -> die "-d: seconds, at least 0.1: %s" v in
  let sort = match value set 's' with
    | None -> Cpu
    | Some v -> match List.find_opt (fun c -> column_name c = String.lowercase_ascii v) columns with
      | Some c -> c
      | None -> die "-s: cpu, mem, pid, threads or name: %s" v in
  if Sys.getenv_opt "MYNOS_STDOUT" <> None then
    die "its output is not a console: top -b prints the table";
  let prev = ref (sample ()) in
  let st = { rows = []; all = []; load = { busy = 0.; each = [||] }; k = (!prev).k;
             selected = -1; top = 0;
             sort; reverse = false; tree = flag set 't'; search = ""; filter = "";
             mode = Table; message = "" } in
  let restore () =
    (try Mynos.console_mode ~canon:true ~echo:true () with _ -> ());
    print_string (reset ^ esc ^ "?25h" ^ esc ^ "?1049l"); flush stdout in
  Fun.protect ~finally:restore (fun () ->
      print_string (esc ^ "?1049h" ^ esc ^ "?25l" ^ esc ^ "2J"); flush stdout;
      (* the first numbers after a short interval, not after SECS *)
      Mynos.sleep 0.2;
      refresh st prev;
      let next = ref (Mynos.uptime () +. delay) in
      let rec loop () =
        draw st;
        let left = !next -. Mynos.uptime () in
        let keys = if left > 0. then key left else [] in
        let go_on = List.for_all (fun k -> handle st k) keys in
        if go_on then begin
          if Mynos.uptime () >= !next then begin
            refresh st prev;
            next := Mynos.uptime () +. delay
          end else st.rows <- arrange st;
          loop ()
        end in
      loop ())
