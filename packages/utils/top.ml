(* top [-b] [-n N] [-d SECS]: the processes, the busiest first, as they
   run: the share of the processor each one had in the last interval, its
   memory (its pages in memory), its threads, its page faults a second,
   and above them the processors' load (all of them, then each one's)
   and the memory in use. On the
   console it draws the table again every SECS seconds (1) until q; with
   -b, or when its output goes to a file, it prints N tables (1) one
   after the other.

   The numbers and how they are taken: Procs. htop shows the same in a
   screen that scrolls, sorts and ends processes. *)

open Util
open Procs

let rows prev now =
  let load, rs = Procs.rows prev now in
  (load, List.sort by_cpu rs)

let table ?(max_rows = max_int) (k : Mynos.process_stats) load rs =
  let total, used = memory k in
  let b = Buffer.create 4096 in
  let n = Array.length load.each in
  Printf.bprintf b "up %s, %d processes, %d threads; CPU %.0f%% busy%s; memory %d of %d MB in use\n"
    (uptime k) (List.length rs)
    (List.fold_left (fun n r -> n + r.threads) 0 rs) load.busy
    (if n > 1 then Printf.sprintf " (%d processors)" n else "")
    (used / 1024) (total / 1024);
  (* each processor's: CPU0 12%  CPU1 3% ... *)
  if n > 1 then
    Buffer.add_string b (String.concat "  " (Array.to_list (Array.mapi (fun i v ->
        Printf.sprintf "CPU%d %.0f%%" i v) load.each)) ^ "\n");
  Buffer.add_char b '\n';
  Printf.bprintf b "%5s %5s %9s %4s %7s  %s\n" "PID" "%CPU" "MEM KB" "THR" "FLT/s" "NAME";
  List.iteri (fun i r ->
      if i < max_rows then
        Printf.bprintf b "%5d %5.1f %9d %4d %7.0f  %s\n" r.pid r.cpu r.mem_kb r.threads r.faults r.pname) rs;
  Buffer.contents b

(* the rows text takes on a screen [cols] wide: a line longer than that
   goes on in the next row (the first line, with four processors and
   2 GB, is longer than 80 columns) *)
let screen_rows cols text =
  let ls = String.split_on_char '\n' text in
  let ls = match List.rev ls with "" :: r -> List.rev r | _ -> ls in
  List.fold_left (fun n l -> n + max 1 ((String.length l + cols - 1) / max 1 cols)) 0 ls

(* a key within [secs] seconds, on the console in raw mode: VTIME tenths *)
let key secs =
  let buf = Bytes.create 16 in
  let deadline = Mynos.uptime () +. secs in
  let rec go () =
    let left = deadline -. Mynos.uptime () in
    if left <= 0. then None
    else begin
      Mynos.console_mode ~canon:false ~echo:false ~vmin:0
        ~vtime:(max 1 (min 255 (int_of_float (left *. 10.)))) ();
      match input stdin buf 0 16 with
      | 0 -> go ()
      | n -> Some (Bytes.sub_string buf 0 n)
    end in
  go ()

let main () =
  let set, operands = parse ~flags:"b" ~valued:"nd" ~usage:"[-b] [-n N] [-d SECS]" "top" in
  if operands <> [] then usage "[-b] [-n N] [-d SECS]";
  let delay = match value set 'd' with
    | None -> 1.
    | Some v -> match float_of_string_opt v with
      | Some d when d >= 0.1 -> d
      | _ -> die "-d: seconds, at least 0.1: %s" v in
  let redirected = Sys.getenv_opt "MYNOS_STDOUT" <> None in
  if flag set 'b' || redirected then begin
    let rounds = int_value set 'n' 1 in
    let prev = ref (sample ()) in
    for i = 1 to rounds do
      Mynos.sleep delay;
      let now = sample () in
      let load, rs = rows !prev now in
      if i > 1 then print_newline ();
      print_string (table now.k load rs);
      flush stdout;
      prev := now
    done
  end else begin
    let rounds = int_value set 'n' max_int in
    let cols, lines = Console.size () in
    let restore () =
      (try Mynos.console_mode ~canon:true ~echo:true () with _ -> ());
      print_string "\027[?25h"; flush stdout in
    Fun.protect ~finally:restore (fun () ->
        print_string "\027[?25l"; flush stdout;
        let prev = ref (sample ()) in
        let rec loop i =
          if i <= rounds then
            match key delay with
            | Some k when String.contains k 'q' || String.contains k '\003' -> ()
            | _ ->
              let now = sample () in
              let load, rs = rows !prev now in
              prev := now;
              (* as many processes as the screen has rows for under the
                 lines above them, as wide as they are, and "q quits" *)
              let head = screen_rows cols (table ~max_rows:0 now.k load rs) in
              print_string ("\027[H\027[2J" ^ table ~max_rows:(max 1 (lines - head - 1)) now.k load rs
                            ^ "q quits");
              flush stdout;
              loop (i + 1) in
        loop 1);
    print_newline ()
  end
