(* MyNOS BASIC: a program compiled to instructions, and run
   (doc/decisions/basic.md).

   Each unit (the main program, a SUB, a FUNCTION, a line typed at
   Ready.) is an array of instructions; the blocks become jumps. FOR keeps
   its limit and step in its frame, by the loop's number, so that a GOTO
   out of a loop needs nothing to undo. Every jump's target is a number or
   a name written in the program: they are all checked before the program
   starts (no jump into a block, none into or out of a procedure).

   The machine around (the screen, the keys, Esc, what happens at a
   Break) is the [host]'s: the interpreter calls it, and waits in it. A
   Break waits in [host.on_break] (the machine's Ready., nested): it
   returns to go on (CONT), or raises to give the program up. *)

open Ast

type loc = {
  line : int;                           (* in the text, from 1 *)
  number : int option;                  (* its BASIC number *)
  stmt : int;                           (* the statement's place in its line, from 0 *)
  span : int * int;                     (* its bytes in the line's text: STEP shows them *)
  task : int;                           (* the task whose code it is (0: the program's) *)
}

let loc_at line number = { line; number; stmt = 0; span = (0, 0); task = 0 }

exception Basic_error of string * loc option
exception End_program
exception Interrupted                   (* Esc, inside a long operation *)

let error_text msg loc =
  let t = match loc with Some { task; _ } when task > 0 -> Printf.sprintf " (task %d)" task | _ -> "" in
  match loc with
  | None -> msg
  | Some { number = Some n; _ } -> Printf.sprintf "%s in %d%s" msg n t
  | Some { line; _ } -> Printf.sprintf "%s at line %d%s" msg line t

let fail msg = raise (Value.Error msg)
let failf fmt = Printf.ksprintf fail fmt

(* a link to another machine (LINK): lines of text, both ways *)
type link = {
  peer : string;                        (* its address *)
  send_line : string -> unit;           (* raises Value.Error when it cannot *)
  recv_line : float -> string option;   (* waits at most so many seconds: None; End_of_file: gone *)
  close : unit -> unit;
}

type host = {
  print : string -> unit;
  column : unit -> int;                 (* the cursor's, from 0 *)
  input : unit -> string option;        (* a line typed; None: Esc *)
  poll : unit -> bool;                  (* Esc pressed since the last call *)
  on_break : loc option -> unit;
  command : string -> Value.t list -> unit;
  point : int -> int -> int;
  inkey : unit -> string;
  held : unit -> int;
      (** the keys held down now (STICK, STRIG): 1 up, 2 right, 4 down,
          8 left, 16 space *)
  timer : unit -> float;                (* seconds, from the machine's start *)
  (* the things of 2026: each waits, with Esc (Interrupted) and its
     timeout heard, and raises Value.Error with the message to show *)
  ask : string -> string -> float -> string * int;
      (** [ask system question timeout]: the answer, and the tokens it cost *)
  http : string -> string -> string option -> (string * string) list -> float -> int * string * string;
      (** [http meth url body headers timeout]: status, reason, body *)
  request_safe : string -> string -> bool;
      (** whether a service's request only reads *)
  call : string -> string -> string -> float -> string;
      (** [call service request arguments timeout], JSON in and out *)
  confirm : string -> char;             (* a question's answer: Y, N or A *)
  services : unit -> string;
  describe : string -> string;
  trace : bool -> string;               (* on: start; off: stop, and what was recorded *)
  sleep : float -> unit;                (* seconds: a wait for a message *)
  playing : int -> bool;                (* PLAY(n): voice n's music still playing (0: any) *)
  query : string -> Value.t list -> Value.t;   (* the screen's functions: XSIZE, YSIZE, HIT *)
  link_wait : (unit -> unit) -> (string -> unit) -> link;
      (** [link_wait check waiting]: another machine's link, waited for
          on port 6502; [waiting] is told this machine's address, [check]
          is called often (it raises to stop) *)
  link_to : string -> link;             (* a link to the machine waiting at that address *)
}

(* {1 Compiled code} *)

type op = OAdd | OSub | OMul | ODiv | OIDiv | OMod | OPow | OEq | ONe | OLt | OGt | OLe | OGe

type var = Global of Value.t ref | Local of int

type cexpr =
  | CLit of Value.t
  | CVar of var * string                (* the name as written: for "x has no value" *)
  | CIndex of cexpr * cexpr
  | CField of cexpr * string
  | CBuiltin of string * cexpr array
  | CCall of proc * cexpr array
  | CNeg of cexpr
  | CNot of cexpr
  | CAnd of cexpr * cexpr
  | COr of cexpr * cexpr
  | CBin of op * cexpr * cexpr
  | CList of cexpr array
  | CDict of (cexpr * cexpr) array

and access = AIdx of cexpr | AKey of string

and lvalue = { root : var; rname : string; text : bool; path : access list }

and pitem = PExpr of cexpr | PSemi | PComma

and instr =
  | IPrint of pitem array
  | IInput of string option * lvalue array
  | IAssign of lvalue * cexpr
  | IJump of int
  | IJump_unless of cexpr * int
  | IFor_init of lvalue * cexpr * cexpr * cexpr option * int * int   (* var, from, to, step, loop, exit *)
  | IFor_next of lvalue * int * int                                  (* var, loop, body *)
  | IEach_init of lvalue * cexpr * int * int                          (* var, source, loop, exit *)
  | IEach_next of lvalue * int * int
  | IGosub of int
  | IReturn
  | IReturn_value of cexpr
  | IExit_proc
  | IOn of cexpr * bool * int array
  | ICall of proc * cexpr array
  | IDim of (lvalue * cexpr array) array
  | IAppend of lvalue * cexpr
  | IRemove of lvalue * cexpr
  | IRead of lvalue array
  | IRestore of int
  | IEnd
  | IStop
  | IDigits of cexpr
  | IRandomize of cexpr option
  | ICommand of string * cexpr array
  | INop

and proc = {
  pname : string;                       (* as written *)
  is_function : bool;
  params : (int * bool) array;          (* slot, a $ name *)
  mutable nlocals : int;
  mutable code : instr array;
  mutable locs : loc option array;
  mutable nloops : int;
  mutable tries : (int * int * int) array;   (* TRY's body (from, to), its CATCH *)
  mutable starts : bool array;          (* the instructions that start a statement (a program's:
                                           the debugger counts them; a line typed: none) *)
  mutable local_names : (string, int) Hashtbl.t;   (* a procedure's locals: a line typed at a
                                                      stop inside it sees them *)
}

type loop = {
  mutable limit : Number.t;
  mutable step : Number.t;
  mutable items : Value.t array;
  mutable pos : int;
}

type frame = {
  locals : Value.t array;
  loops : loop array;
  mutable gosubs : int list;
  mutable ngosubs : int;
}

type program = {
  source : string list;                 (* its text: a task compiles it again, for its own variables *)
  main : proc;
  procs : (string, proc) Hashtbl.t;
  data : (Ast.data_item * loc) array;
}

(* {1 The machine's state} *)

(* The debugger (phase 4, "The debugger"). A run counts the statements it
   starts; STEP stops after a number of them, BREAK before a line. To go
   back, the program is run again from its start, to the statement
   wanted, with what came from outside the first time taken from the
   run's journal: lines typed, keys, the time, the answers of the model,
   the network and the services, the permissions, the random seeds, and
   the stops at Ready. (what was typed there, and the screen as it was
   left). The OCaml stack of the procedures is rebuilt by running them,
   so a step back into a FUNCTION already returned works as any other. *)

type stop_kind = Stop_break | Stop_step | Stop_point

type event =
  | J_input of string option
  | J_inkey of string * int             (* the same key (or none) n times *)
  | J_timer of float * int
  | J_play of bool * int                (* PLAY(n)'s answers, the same n times *)
  | J_held of int * int                 (* the keys held down (STICK, STRIG), the same n times *)
  | J_answer of string * (string, string) result * string * loc option
      (** an ASK$, HTTP$ or CALL: its key, its result, what it was, where *)
  | J_interrupted                       (* Esc while waiting for one *)
  | J_confirm of char
  | J_seed of Random.State.t
  | J_stop of stop_record

and stop_record = {
  at : int;                             (* the statements started then *)
  inside : bool;                        (* Esc inside a statement (run again after it) *)
  mutable lines : string list;          (* typed there, newest first *)
  mutable restore : unit -> unit;       (* the screen as it was left *)
}

type t = {
  globals : (string, Value.t ref) Hashtbl.t;
  mutable data_pos : int;
  mutable depth : int;
  mutable host : host;
  mutable interrupt : bool;
  mutable budget : int;
  mutable program : program option;
  mutable max_depth : int;
  mutable max_gosubs : int;
  mutable caught : (string * loc option) option;   (* ERR$, ERL *)
  (* the model's costs, for the session *)
  mutable questions : int;
  mutable tokens : int;
  mutable max_questions : int;
  mutable max_tokens : int;
  (* what this run may reach: hosts, "service/request" *)
  mutable allowed : string list;
  mutable all_hosts : bool;
  mutable all_calls : bool;
  (* the record of ASK$ and HTTP$, and REPLAY's *)
  mutable record : exchange list;       (* newest first *)
  mutable replay : exchange array option;
  mutable replay_pos : int;
  mutable tracing : bool;
  mutable granted : string list;        (* for the session: basic --allow ("*": all) *)
  (* the debugger *)
  mutable steps : int;                  (* statements started in this run *)
  mutable stop_at : int;                (* STEP: stop when [steps] is this *)
  breaks : (int, unit) Hashtbl.t;       (* BREAK: the text lines *)
  mutable stopping : stop_kind;         (* why on_break is called *)
  mutable stop_inside : bool;
  mutable journal : event list;         (* newest first *)
  mutable back : event array;           (* going back: the journal run again *)
  mutable back_pos : int;
  mutable back_to : int;                (* the statements to start; -1: not going back *)
  mutable apply_stop : stop_record -> unit;   (* the Ready.'s, for a stop run again *)
  mutable undone : (string * loc option) list;   (* gone back over, and not undone *)
  mutable future : exchange list;       (* answers gone back over, for going forward again *)
  mutable stmt_loc : loc option;        (* the statement running *)
  mutable stop_ctx : (proc * frame) option;   (* where the stop is: its procedure's locals *)
  (* the tasks (phase 4, "Tasks") *)
  mutable task_id : int;                (* this machine's task: 0, the program *)
  mutable parent_id : int;
  mutable no_back : string option;      (* why this run cannot be gone back in: a task, a link *)
}

and exchange = { key : string; shown : string; result : (string, string) result }

let create host = {
  globals = Hashtbl.create 64; data_pos = 0; depth = 0; host; interrupt = false;
  budget = 1000; program = None; max_depth = 10_000; max_gosubs = 1000; caught = None;
  questions = 0; tokens = 0; max_questions = 100; max_tokens = 200_000;
  allowed = []; all_hosts = false; all_calls = false;
  record = []; replay = None; replay_pos = 0; tracing = false; granted = [];
  steps = 0; stop_at = max_int; breaks = Hashtbl.create 8; stopping = Stop_break; stop_inside = false;
  journal = []; back = [||]; back_pos = 0; back_to = -1; apply_stop = (fun _ -> ());
  undone = []; future = []; stmt_loc = None; stop_ctx = None;
  task_id = 0; parent_id = 0; no_back = None;
}

let global m name =
  match Hashtbl.find_opt m.globals name with
  | Some r -> r
  | None -> let r = ref Value.Unset in Hashtbl.replace m.globals name r; r

(* {1 Compiling} *)

exception Compile_error of string * loc option

let cerror loc msg = raise (Compile_error (msg, loc))

let arguments n = if n = 1 then "1 argument" else Printf.sprintf "%d arguments" n

let is_text_name n = String.ends_with ~suffix:"$" n

let arity = function
  | "PI" | "INKEY$" | "TIMER" | "ERR$" | "ERL" | "PARENT" | "TASK" -> (0, 0)
  | "RECEIVE" | "LINK" -> (0, 1)
  | "PLAY" | "HIT" | "STICK" | "STRIG" -> (1, 1)
  | "XSIZE" | "YSIZE" -> (0, 0)
  | "SPAWN" -> (1, max_int)
  | "ASK$" -> (1, 2)
  | "HTTP$" -> (1, 3)
  | "CALL" -> (2, 3)
  | "RND" -> (0, 1)
  | "ROUND" -> (1, 2)
  | "MID$" | "INSTR" -> (2, 3)
  | "CLOSE" -> (3, 3)
  | "BITAND" | "BITOR" | "BITXOR" | "LEFT$" | "RIGHT$" | "STRING$" | "HAS" | "POINT" -> (2, 2)
  | _ -> (1, 1)

type block =
  | B_for of { var : string; loop : int; start : int; mutable exits : int list; id : int }
  | B_while of { start : int; test : int; mutable exits : int list; id : int }
  | B_if of { mutable pending : int option; mutable ends : int list; id : int; mutable had_else : bool }
  | B_try of { start : int; mutable catch_jump : int; id : int }

let block_id = function B_for b -> b.id | B_while b -> b.id | B_if b -> b.id | B_try b -> b.id
let block_kind = function B_for _ -> "FOR" | B_while _ -> "WHILE" | B_if _ -> "IF" | B_try _ -> "TRY"

(* a unit being compiled *)
type unit_state = {
  proc : proc;
  is_main : bool;
  kind : string;                        (* "SUB", "FUNCTION", "" *)
  code : (instr * loc option) Queue.t;
  mutable pc : int;
  mutable blocks : block list;
  names : (string, int) Hashtbl.t;      (* its locals *)
  globals_of : (string, unit) Hashtbl.t;
  upatches : (int, instr) Hashtbl.t;    (* instructions whose targets came later *)
  mutable utries : (int * int * int) list;
  mutable ustarts : int list;           (* where statements start *)
  at_stop : bool;                       (* a line typed at a stop in a procedure: a name not
                                           its local is the program's *)
}

type fixup = {
  f_unit : unit_state;
  f_pc : int;
  f_target : jump;
  f_path : int list;                    (* the blocks around the jump, innermost first *)
  f_kw : string;
  f_loc : loc option;
  f_patch : int -> instr;               (* the instruction, its target known *)
}

type target = { t_unit : unit_state; t_pc : int; t_path : (int * string) list; t_data : int }

let emit u loc i = Queue.add (i, loc) u.code; u.pc <- u.pc + 1; u.pc - 1

let new_proc name is_function = {
  pname = name; is_function; params = [||]; nlocals = 0; code = [||]; locs = [||]; nloops = 0;
  tries = [||]; starts = [||]; local_names = Hashtbl.create 1 }

(* the compiler of one program (or one line at Ready.) *)
type compiler = {
  m : t;
  procs : (string, proc) Hashtbl.t;
  subs : (string, unit) Hashtbl.t;
  mutable fixups : fixup list;
  targets : (string, target) Hashtbl.t;     (* "#10", "again" *)
  mutable data : (Ast.data_item * loc) list;
  mutable ndata : int;
  mutable next_id : int;
}

let var_of c u name =
  if u.is_main || Hashtbl.mem u.globals_of name then Global (global c.m name)
  else match Hashtbl.find_opt u.names name with
    | Some i -> Local i
    | None when u.at_stop -> Global (global c.m name)
    | None ->
      let i = u.proc.nlocals in
      Hashtbl.replace u.names name i;
      u.proc.nlocals <- i + 1;
      Local i

let rec cexpr c u loc (e : expr) : cexpr =
  let ce = cexpr c u loc in
  match e with
  | Lit v -> CLit v
  | Var n ->
    if Hashtbl.mem c.procs n then cerror loc (Printf.sprintf "%s needs brackets: %s()" n n);
    CVar (var_of c u n, n)
  | Index (a, i) -> CIndex (ce a, ce i)
  | Field (a, k) -> CField (ce a, k)
  | Paren (n, args) ->
    (match Hashtbl.find_opt c.procs n with
     | Some p when p.is_function ->
       if Array.length p.params <> List.length args then
         cerror loc (Printf.sprintf "%s takes %s" p.pname (arguments (Array.length p.params)));
       CCall (p, Array.of_list (List.map ce args))
     | Some p -> cerror loc (Printf.sprintf "%s is a SUB: it gives no value" p.pname)
     | None ->
       if args = [] then cerror loc ("No FUNCTION " ^ n);
       List.fold_left (fun acc i -> CIndex (acc, ce i)) (CVar (var_of c u n, n)) args)
  | Builtin ("SPAWN", (Lit (Value.Str n) :: rest)) ->
    (match Hashtbl.find_opt c.procs n with
     | Some p ->
       if Array.length p.params <> List.length rest then
         cerror loc (Printf.sprintf "%s takes %s" p.pname (arguments (Array.length p.params)));
       CBuiltin ("SPAWN", Array.of_list (CLit (Value.Str n) :: List.map ce rest))
     | None -> cerror loc ("No SUB or FUNCTION " ^ n))
  | Builtin (f, args) ->
    let lo, hi = arity f in
    let n = List.length args in
    if n < lo || n > hi then cerror loc (Printf.sprintf "%s takes %s" f
                                           (if lo = hi then string_of_int lo ^ (if lo = 1 then " argument" else " arguments")
                                            else Printf.sprintf "%d to %d arguments" lo hi));
    CBuiltin (f, Array.of_list (List.map ce args))
  | Neg a -> CNeg (ce a)
  | Not a -> CNot (ce a)
  | Binop ("AND", a, b) -> CAnd (ce a, ce b)
  | Binop ("OR", a, b) -> COr (ce a, ce b)
  | Binop (op, a, b) ->
    let o = match op with
      | "+" -> OAdd | "-" -> OSub | "*" -> OMul | "/" -> ODiv | "\\" -> OIDiv | "MOD" -> OMod | "^" -> OPow
      | "=" -> OEq | "<>" -> ONe | "<" -> OLt | ">" -> OGt | "<=" -> OLe | ">=" -> OGe
      | _ -> cerror loc ("Unknown operator " ^ op) in
    CBin (o, ce a, ce b)
  | List_lit l -> CList (Array.of_list (List.map ce l))
  | Dict_lit l -> CDict (Array.of_list (List.map (fun (k, v) -> (ce k, ce v)) l))

let lvalue c u loc (e : expr) : lvalue =
  let rec go e acc =
    match e with
    | Var n -> (n, acc)
    | Index (a, i) -> go a (AIdx (cexpr c u loc i) :: acc)
    | Field (a, k) -> go a (AKey k :: acc)
    | Paren (n, args) ->
      if Hashtbl.mem c.procs n then cerror loc ("Cannot assign to " ^ n);
      (n, List.map (fun i -> AIdx (cexpr c u loc i)) args @ acc)
    | _ -> cerror loc "Syntax error: a variable expected" in
  let n, path = go e [] in
  if Hashtbl.mem c.procs n then cerror loc ("Cannot assign to " ^ n);
  { root = var_of c u n; rname = n; text = is_text_name n; path }

let fresh_id c = c.next_id <- c.next_id + 1; c.next_id

let path_ids u = List.map block_id u.blocks

let add_fixup c u loc kw target make =
  let at = u.pc in
  c.fixups <- { f_unit = u; f_pc = at; f_target = target; f_path = path_ids u; f_kw = kw; f_loc = loc;
                f_patch = make } :: c.fixups;
  ignore (emit u loc INop)

let set_patch _c u at i = Hashtbl.replace u.upatches at i

let rec stmt c u loc (s : Ast.stmt) =
  let ce = cexpr c u loc in
  let em i = ignore (emit u loc i) in
  match s with
  | Print items ->
    em (IPrint (Array.of_list (List.map (function
        | Item e -> PExpr (ce e) | Semicolon -> PSemi | Comma -> PComma) items)))
  | Input (p, ts) -> em (IInput (p, Array.of_list (List.map (lvalue c u loc) ts)))
  | Assign (t, e) -> let lv = lvalue c u loc t in em (IAssign (lv, ce e))
  | If_line (cond, th, els) ->
    let depth = List.length u.blocks in
    let test = emit u loc INop in
    List.iter (stmt c u loc) th;
    if List.length u.blocks <> depth then cerror loc "A block cannot begin or end in a one-line IF";
    (match els with
     | None -> set_patch c u test (IJump_unless (ce cond, u.pc))
     | Some e ->
       let j = emit u loc INop in
       set_patch c u test (IJump_unless (ce cond, u.pc));
       List.iter (stmt c u loc) e;
       if List.length u.blocks <> depth then cerror loc "A block cannot begin or end in a one-line IF";
       set_patch c u j (IJump u.pc))
  | If_block cond ->
    let test = emit u loc INop in
    let b = B_if { pending = Some test; ends = []; id = fresh_id c; had_else = false } in
    set_patch c u test (IJump_unless (ce cond, -1));
    u.blocks <- b :: u.blocks
  | Elseif cond ->
    (match u.blocks with
     | B_if b :: _ ->
       if b.had_else then cerror loc "ELSEIF after ELSE";
       let j = emit u loc INop in
       b.ends <- j :: b.ends;
       (match b.pending with
        | Some t -> (match Hashtbl.find u.upatches (t) with
            | IJump_unless (e, _) -> set_patch c u t (IJump_unless (e, u.pc))
            | _ -> ())
        | None -> ());
       let test = emit u loc INop in
       set_patch c u test (IJump_unless (ce cond, -1));
       b.pending <- Some test
     | _ -> cerror loc "ELSEIF without IF")
  | Else ->
    (match u.blocks with
     | B_if b :: _ ->
       if b.had_else then cerror loc "Two ELSEs";
       b.had_else <- true;
       let j = emit u loc INop in
       b.ends <- j :: b.ends;
       (match b.pending with
        | Some t -> (match Hashtbl.find u.upatches (t) with
            | IJump_unless (e, _) -> set_patch c u t (IJump_unless (e, u.pc))
            | _ -> ())
        | None -> ());
       b.pending <- None
     | _ -> cerror loc "ELSE without IF")
  | Try ->
    u.blocks <- B_try { start = u.pc; catch_jump = -1; id = fresh_id c } :: u.blocks
  | Catch ->
    (match u.blocks with
     | B_try b :: _ ->
       if b.catch_jump >= 0 then cerror loc "Two CATCHes";
       let j = emit u loc INop in
       b.catch_jump <- j;
       u.utries <- (b.start, j, j + 1) :: u.utries
     | _ -> cerror loc "CATCH without TRY")
  | End_try ->
    (match u.blocks with
     | B_try b :: rest ->
       if b.catch_jump < 0 then cerror loc "TRY without CATCH";
       set_patch c u b.catch_jump (IJump u.pc);
       u.blocks <- rest
     | b :: _ -> cerror loc (Printf.sprintf "END TRY inside a %s block" (block_kind b))
     | [] -> cerror loc "END TRY without TRY")
  | End_if ->
    (match u.blocks with
     | B_if b :: rest ->
       (match b.pending with
        | Some t -> (match Hashtbl.find u.upatches (t) with
            | IJump_unless (e, _) -> set_patch c u t (IJump_unless (e, u.pc))
            | _ -> ())
        | None -> ());
       List.iter (fun j -> set_patch c u j (IJump u.pc)) b.ends;
       u.blocks <- rest
     | b :: _ -> cerror loc (Printf.sprintf "END IF inside a %s block" (block_kind b))
     | [] -> cerror loc "END IF without IF")
  | For (v, a, b, st) ->
    if is_text_name v then cerror loc "FOR needs a name without $";
    let lv = lvalue c u loc (Var v) in
    let loop = u.proc.nloops in
    u.proc.nloops <- loop + 1;
    let start = emit u loc INop in
    set_patch c u start (IFor_init (lv, ce a, ce b, Option.map ce st, loop, -1));
    u.blocks <- B_for { var = v; loop; start; exits = []; id = fresh_id c } :: u.blocks
  | For_each (v, src) ->
    let lv = lvalue c u loc (Var v) in
    let loop = u.proc.nloops in
    u.proc.nloops <- loop + 1;
    let start = emit u loc INop in
    set_patch c u start (IEach_init (lv, ce src, loop, -1));
    u.blocks <- B_for { var = v; loop; start; exits = []; id = fresh_id c } :: u.blocks
  | Next v ->
    (match u.blocks with
     | B_for b :: rest ->
       (match v with
        | Some n when n <> b.var -> cerror loc (Printf.sprintf "NEXT %s, but the loop is on %s" n b.var)
        | _ -> ());
       let lv = lvalue c u loc (Var b.var) in
       let next =
         match Hashtbl.find u.upatches (b.start) with
         | IEach_init _ -> IEach_next (lv, b.loop, b.start + 1)
         | _ -> IFor_next (lv, b.loop, b.start + 1) in
       em next;
       (match Hashtbl.find u.upatches (b.start) with
        | IFor_init (lv, a, l, s, lp, _) -> set_patch c u b.start (IFor_init (lv, a, l, s, lp, u.pc))
        | IEach_init (lv, s, lp, _) -> set_patch c u b.start (IEach_init (lv, s, lp, u.pc))
        | _ -> ());
       List.iter (fun j -> set_patch c u j (IJump u.pc)) b.exits;
       u.blocks <- rest
     | b :: _ -> cerror loc (Printf.sprintf "NEXT inside a %s block" (block_kind b))
     | [] -> cerror loc "NEXT without FOR")
  | While cond ->
    let test = emit u loc INop in
    set_patch c u test (IJump_unless (ce cond, -1));
    u.blocks <- B_while { start = test; test; exits = []; id = fresh_id c } :: u.blocks
  | End_while ->
    (match u.blocks with
     | B_while b :: rest ->
       em (IJump b.start);
       (match Hashtbl.find u.upatches (b.test) with
        | IJump_unless (e, _) -> set_patch c u b.test (IJump_unless (e, u.pc))
        | _ -> ());
       List.iter (fun j -> set_patch c u j (IJump u.pc)) b.exits;
       u.blocks <- rest
     | b :: _ -> cerror loc (Printf.sprintf "END WHILE inside a %s block" (block_kind b))
     | [] -> cerror loc "END WHILE without WHILE")
  | Exit ("FOR" | "WHILE" as w) ->
    let rec find = function
      | (B_for b) :: _ when w = "FOR" -> let j = emit u loc INop in b.exits <- j :: b.exits
      | (B_while b) :: _ when w = "WHILE" -> let j = emit u loc INop in b.exits <- j :: b.exits
      | _ :: rest -> find rest
      | [] -> cerror loc ("EXIT " ^ w ^ " outside a " ^ w ^ " loop") in
    find u.blocks
  | Exit w ->
    if u.kind <> w then cerror loc ("EXIT " ^ w ^ " outside a " ^ w);
    em IExit_proc
  | Goto j -> add_fixup c u loc "GOTO" j (fun pc -> IJump pc)
  | Gosub j -> add_fixup c u loc "GOSUB" j (fun pc -> IGosub pc)
  | On (e, gosub, js) ->
    (* each target checked as a GOTO or GOSUB of its own *)
    let n = List.length js in
    let targets = Array.make n 0 in
    let at = emit u loc INop in
    let ce_e = ce e in
    List.iteri (fun i j ->
        c.fixups <- { f_unit = u; f_pc = at; f_target = j; f_path = path_ids u;
                      f_kw = (if gosub then "GOSUB" else "GOTO"); f_loc = loc;
                      f_patch = (fun pc -> targets.(i) <- pc; IOn (ce_e, gosub, targets)) } :: c.fixups) js
  | Return None -> em IReturn
  | Return (Some e) ->
    if u.kind <> "FUNCTION" then cerror loc "RETURN with a value outside a FUNCTION";
    em (IReturn_value (ce e))
  | Sub _ | Function _ | End_sub | End_function -> ()   (* the units are cut before *)
  | Global names ->
    if u.is_main then cerror loc "GLOBAL is for SUBs and FUNCTIONs";
    ignore names
  | Dim ds ->
    em (IDim (Array.of_list (List.map (fun (n, sizes) ->
        (lvalue c u loc (Var n), Array.of_list (List.map ce sizes))) ds)))
  | Append (t, e) -> em (IAppend (lvalue c u loc t, ce e))
  | Remove (t, e) -> em (IRemove (lvalue c u loc t, ce e))
  | Data _ -> ()
  | Read ts -> em (IRead (Array.of_list (List.map (lvalue c u loc) ts)))
  | Restore None -> em (IRestore 0)
  | Restore (Some j) ->
    c.fixups <- { f_unit = u; f_pc = u.pc; f_target = j; f_path = []; f_kw = "RESTORE"; f_loc = loc;
                  f_patch = (fun d -> IRestore d) } :: c.fixups;
    em INop
  | End -> em IEnd
  | Stop -> em IStop
  | Digits e -> em (IDigits (ce e))
  | Randomize e -> em (IRandomize (Option.map ce e))
  | Call_sub (n, args) ->
    (match Hashtbl.find_opt c.procs n with
     | Some p when not p.is_function ->
       if Array.length p.params <> List.length args then
         cerror loc (Printf.sprintf "%s takes %s" p.pname (arguments (Array.length p.params)));
       em (ICall (p, Array.of_list (List.map ce args)))
     | _ -> cerror loc ("No SUB " ^ n))
  | Command (k, args) -> em (ICommand (k, Array.of_list (List.map ce args)))
  | Ready_command (k, _) -> cerror loc (k ^ " only at Ready.")

(* the queue of a unit as its code, the patches applied *)
let finish c u =
  let n = Queue.length u.code in
  let code = Array.make n INop and locs = Array.make n None in
  let i = ref 0 in
  Queue.iter (fun (ins, loc) ->
      code.(!i) <- (match Hashtbl.find_opt u.upatches !i with Some p -> p | None -> ins);
      locs.(!i) <- loc;
      incr i) u.code;
  u.proc.code <- code;
  u.proc.locs <- locs;
  if not u.is_main then u.proc.local_names <- u.names;
  u.proc.starts <- (if u.ustarts = [] then [||] else begin
      let a = Array.make n false in
      List.iter (fun i -> if i < n then a.(i) <- true) u.ustarts;
      a
    end);
  (* the innermost first: the smallest body *)
  u.proc.tries <- Array.of_list (List.sort (fun (a, b, _) (c, d, _) -> compare (b - a) (d - c)) u.utries)

let new_unit proc is_main kind =
  { proc; is_main; kind; code = Queue.create (); pc = 0; blocks = []; names = Hashtbl.create 16;
    globals_of = Hashtbl.create 4; upatches = Hashtbl.create 16; utries = []; ustarts = []; at_stop = false }

let resolve c =
  List.iter (fun f ->
      let key, what = match f.f_target with
        | Line_number n -> ("#" ^ string_of_int n, "line " ^ string_of_int n)
        | Label l -> (l, "label " ^ l) in
      match Hashtbl.find_opt c.targets key with
      | None -> cerror f.f_loc ("No " ^ what)
      | Some t when f.f_kw = "RESTORE" ->
        set_patch c f.f_unit f.f_pc (f.f_patch t.t_data)
      | Some t ->
        if t.t_unit != f.f_unit then begin
          if f.f_unit.is_main then cerror f.f_loc (Printf.sprintf "%s into a %s" f.f_kw t.t_unit.kind)
          else cerror f.f_loc (Printf.sprintf "%s out of a %s" f.f_kw f.f_unit.kind)
        end;
        (* every block around the target must be around the jump too *)
        (match List.find_opt (fun (id, _) -> not (List.mem id f.f_path)) (List.rev t.t_path) with
         | Some (_, kind) -> cerror f.f_loc (Printf.sprintf "%s into a %s block" f.f_kw kind)
         | None -> ());
        set_patch c f.f_unit f.f_pc (f.f_patch t.t_pc)) (List.rev c.fixups)

let check_closed u last_loc =
  match u.blocks with
  | [] -> ()
  | b :: _ ->
    let what = match b with
      | B_for _ -> "FOR without NEXT" | B_while _ -> "WHILE without END WHILE"
      | B_if _ -> "IF without END IF" | B_try _ -> "TRY without END TRY" in
    cerror last_loc what

(* [compile m lines]: a program's text, its lines in order *)
let compile m (lines : string list) : program =
  let subs = Parser.sub_names lines in
  let parsed =
    List.mapi (fun i s ->
        let loc0 = Some (loc_at (i + 1) None) in
        match Parser.line ~subs:(Hashtbl.mem subs) (i + 1) s with
        | l -> l
        | exception Parser.Error msg ->
          (* its number, if it has one, for the error *)
          let num = match Lexer.tokens s with
            | { Lexer.tok = Lexer.Number n; _ } :: _ -> int_of_string_opt n
            | _ -> None
            | exception _ -> None in
          cerror (match num with Some n -> Some (loc_at (i + 1) (Some n)) | None -> loc0) msg
        | exception Number.Error msg -> cerror loc0 msg) lines in
  let loc_of (l : Ast.line) = Some (loc_at l.text_line l.number) in
  (* a statement's: where it is in its line; and whether the debugger
     counts it (the ends of blocks only jump) *)
  let stmt_loc (l : Ast.line) i =
    Some { line = l.text_line; number = l.number; stmt = i;
           span = (match List.nth_opt l.spans i with Some sp -> sp | None -> (0, 0)); task = m.task_id } in
  let counted = function
    | Else | Elseif _ | End_if | End_while | Try | Catch | End_try | Global _ | Data _ -> false
    | _ -> true in
  let c = { m; procs = Hashtbl.create 16; subs; fixups = []; targets = Hashtbl.create 64; data = [];
            ndata = 0; next_id = 0 } in
  (* the procedures first: their names, their parameters, their GLOBALs *)
  let main = new_unit (new_proc "" false) true "" in
  let units = Hashtbl.create 16 in
  let current = ref None in
  List.iter (fun (l : Ast.line) ->
      List.iter (fun s ->
          match s, !current with
          | (Sub (shown, ps) | Function (shown, ps)), None ->
            let n = String.lowercase_ascii shown in
            let is_f = (match s with Function _ -> true | _ -> false) in
            if Hashtbl.mem c.procs n then cerror (loc_of l) ("Two procedures called " ^ n);
            if Parser.is_builtin (String.uppercase_ascii n) then cerror (loc_of l) (n ^ " is a function of BASIC");
            let p = new_proc shown is_f in
            let u = new_unit p false (if is_f then "FUNCTION" else "SUB") in
            let params = List.mapi (fun i pn ->
                if Hashtbl.mem u.names pn then cerror (loc_of l) ("Two parameters called " ^ pn);
                Hashtbl.replace u.names pn i; (i, is_text_name pn)) ps in
            let p = { p with params = Array.of_list params; nlocals = List.length ps } in
            let u = { u with proc = p } in
            Hashtbl.replace c.procs n p;
            Hashtbl.replace units n u;
            current := Some u
          | (Sub _ | Function _), Some _ -> cerror (loc_of l) "A SUB or FUNCTION inside another"
          | (End_sub | End_function), Some u ->
            if (s = End_sub) <> (u.kind = "SUB") then
              cerror (loc_of l) (Printf.sprintf "END %s in a %s" (if s = End_sub then "SUB" else "FUNCTION") u.kind);
            current := None
          | (End_sub | End_function), None -> cerror (loc_of l) "END SUB or END FUNCTION without its start"
          | Global ns, Some u -> List.iter (fun n -> Hashtbl.replace u.globals_of n ()) ns
          | _ -> ()) l.stmts) parsed;
  (match !current with
   | Some u -> cerror None (Printf.sprintf "%s %s without END %s" u.kind u.proc.pname u.kind)
   | None -> ());
  (* the code *)
  let current = ref main in
  let last_loc = ref None in
  List.iter (fun (l : Ast.line) ->
      let loc = loc_of l in
      last_loc := loc;
      (* where its first instruction goes: the line's number and label *)
      let target u = { t_unit = u; t_pc = u.pc;
                       t_path = List.map (fun b -> (block_id b, block_kind b)) u.blocks; t_data = c.ndata } in
      let starts_proc = match l.stmts with (Sub (n, _) | Function (n, _)) :: _ -> Some (String.lowercase_ascii n) | _ -> None in
      let u = match starts_proc with Some n -> Hashtbl.find units n | None -> !current in
      (match l.number with
       | Some n ->
         if Hashtbl.mem c.targets ("#" ^ string_of_int n) then cerror loc (Printf.sprintf "Two lines %d" n);
         Hashtbl.replace c.targets ("#" ^ string_of_int n) (target u)
       | None -> ());
      (match l.label with
       | Some lb ->
         if Hashtbl.mem c.targets lb then cerror loc ("Two labels " ^ lb);
         Hashtbl.replace c.targets lb (target u)
       | None -> ());
      List.iteri (fun i s ->
          match s with
          | Sub (n, _) | Function (n, _) -> current := Hashtbl.find units (String.lowercase_ascii n)
          | End_sub | End_function ->
            check_closed !current loc;
            ignore (emit !current loc (if (!current).kind = "FUNCTION" then
                                         IReturn_value (CLit Value.Unset) else IExit_proc));
            current := main
          | Data items ->
            List.iter (fun it -> c.data <- (it, Option.get loc) :: c.data; c.ndata <- c.ndata + 1) items
          | s ->
            let u = !current in
            let before = u.pc in
            stmt c u (stmt_loc l i) s;
            if counted s && u.pc > before then u.ustarts <- before :: u.ustarts) l.stmts) parsed;
  check_closed main !last_loc;
  resolve c;
  finish c main;
  Hashtbl.iter (fun _ u -> finish c u) units;
  { source = lines; main = main.proc; procs = c.procs; data = Array.of_list (List.rev c.data) }

(* a line typed at Ready.: its own unit, on the program's procedures *)
let compile_line ?ctx m (prog : program option) (s : string) : proc =
  let procs = match prog with Some p -> p.procs | None -> Hashtbl.create 1 in
  let subs = Hashtbl.create 16 in
  Hashtbl.iter (fun n p -> if not p.is_function then Hashtbl.replace subs n ()) procs;
  let l = try Parser.line ~subs:(Hashtbl.mem subs) 0 s with
    | Parser.Error msg -> cerror None msg
    | Number.Error msg -> cerror None msg in
  let c = { m; procs; subs; fixups = []; targets = Hashtbl.create 4; data = []; ndata = 0; next_id = 0 } in
  let u = match ctx with
    | Some ((p : proc), _) when p.pname <> "" ->
      { (new_unit (new_proc "" false) false "") with names = Hashtbl.copy p.local_names; at_stop = true }
    | _ -> new_unit (new_proc "" false) true "" in
  (match l.label with Some lb -> Hashtbl.replace c.targets lb { t_unit = u; t_pc = 0; t_path = []; t_data = 0 } | None -> ());
  List.iter (fun s ->
      match s with
      | Sub _ | Function _ | End_sub | End_function -> cerror None "SUB and FUNCTION only in a program"
      | s -> stmt c u None s) l.stmts;
  check_closed u None;
  resolve c;
  finish c u;
  u.proc

(* {1 Running} *)

let truth = function
  | Value.Bool b -> b
  | Value.Num n -> not (Number.is_zero n)
  | _ -> Value.type_mismatch ()

let num = function Value.Num n -> n | _ -> Value.type_mismatch ()
let str = function Value.Str s -> s | _ -> Value.type_mismatch ()
let int_arg what v = Number.to_int what (num v)

let upper_char c =
  (* ASCII, and Latin-1's letters *)
  if c >= 0x61 && c <= 0x7A then c - 32
  else if c >= 0xE0 && c <= 0xFE && c <> 0xF7 then c - 32
  else c
let lower_char c =
  if c >= 0x41 && c <= 0x5A then c + 32
  else if c >= 0xC0 && c <= 0xDE && c <> 0xD7 then c + 32
  else c
let map_case f s =
  let b = Buffer.create (String.length s) in
  let i = ref 0 and n = String.length s in
  while !i < n do
    let d = String.get_utf_8_uchar s !i in
    let u = Uchar.to_int (Uchar.utf_decode_uchar d) in
    Buffer.add_utf_8_uchar b (Uchar.of_int (f u));
    i := !i + Uchar.utf_decode_length d
  done;
  Buffer.contents b

let index_error i n = failf "Index %d out of 1 to %d" i n

let get_index container idx =
  match container, idx with
  | Value.List l, Value.Num _ ->
    let i = int_arg "Index" idx in
    if i < 1 || i > l.len then index_error i l.len;
    l.items.(i - 1)
  | Value.Dict d, Value.Str k ->
    (match Value.dict_get d k with Some v -> v | None -> failf "No key %s" (Value.quote k))
  | _ -> Value.type_mismatch ()

let get_key container k =
  match container with
  | Value.Dict d -> (match Value.dict_get d k with Some v -> v | None -> failf "No key %s" (Value.quote k))
  | _ -> Value.type_mismatch ()

let make_dim sizes text =
  if List.fold_left (fun acc n -> if n > 0 then acc * n else acc) 1 sizes > Value.max_elements
  || List.exists (fun n -> n > Value.max_elements) sizes then Value.too_large ();
  let rec build = function
    | [] -> if text then Value.Str "" else Value.Num (Number.of_int 0)
    | n :: rest ->
      if n < 0 then failf "DIM of %d elements" n;
      Value.new_list (Array.init n (fun _ -> build rest)) in
  build sizes

(* {2 The journal: what came from outside, for going back} *)

let going_back m = m.back_to >= 0

exception Cannot_go_back

let diverged () = raise Cannot_go_back

(* the next event: from the journal when going back, else [live]'s, kept *)
let outside m live =
  if going_back m && m.back_pos < Array.length m.back then begin
    let e = m.back.(m.back_pos) in
    m.back_pos <- m.back_pos + 1;
    m.journal <- e :: m.journal;
    e
  end else begin
    let e = live () in
    m.journal <- e :: m.journal;
    e
  end

let get_input m =
  match outside m (fun () -> J_input (m.host.input ())) with J_input x -> x | _ -> diverged ()

let get_confirm m q =
  match outside m (fun () -> J_confirm (m.host.confirm q)) with J_confirm c -> c | _ -> diverged ()

(* INKEY$ and TIMER, called in loops: the same value kept once, counted *)
let get_inkey m =
  if going_back m && m.back_pos < Array.length m.back then begin
    match m.back.(m.back_pos) with
    | J_inkey (k, n) ->
      if n > 1 then m.back.(m.back_pos) <- J_inkey (k, n - 1) else m.back_pos <- m.back_pos + 1;
      (match m.journal with
       | J_inkey (k', c) :: rest when k' = k -> m.journal <- J_inkey (k, c + 1) :: rest
       | j -> m.journal <- J_inkey (k, 1) :: j);
      k
    | _ -> diverged ()
  end else begin
    let k = m.host.inkey () in
    (match m.journal with
     | J_inkey (k', c) :: rest when k' = k -> m.journal <- J_inkey (k, c + 1) :: rest
     | j -> m.journal <- J_inkey (k, 1) :: j);
    k
  end

let get_timer m =
  if going_back m && m.back_pos < Array.length m.back then begin
    match m.back.(m.back_pos) with
    | J_timer (t, n) ->
      if n > 1 then m.back.(m.back_pos) <- J_timer (t, n - 1) else m.back_pos <- m.back_pos + 1;
      (match m.journal with
       | J_timer (t', c) :: rest when t' = t -> m.journal <- J_timer (t, c + 1) :: rest
       | j -> m.journal <- J_timer (t, 1) :: j);
      t
    | _ -> diverged ()
  end else begin
    let t = m.host.timer () in
    (match m.journal with
     | J_timer (t', c) :: rest when t' = t -> m.journal <- J_timer (t, c + 1) :: rest
     | j -> m.journal <- J_timer (t, 1) :: j);
    t
  end

(* PLAY(n), asked in loops (WHILE PLAY(0) : WEND): as TIMER *)
let get_play m k =
  if going_back m && m.back_pos < Array.length m.back then begin
    match m.back.(m.back_pos) with
    | J_play (p, n) ->
      if n > 1 then m.back.(m.back_pos) <- J_play (p, n - 1) else m.back_pos <- m.back_pos + 1;
      (match m.journal with
       | J_play (p', c) :: rest when p' = p -> m.journal <- J_play (p, c + 1) :: rest
       | j -> m.journal <- J_play (p, 1) :: j);
      p
    | _ -> diverged ()
  end else begin
    let p = m.host.playing k in
    (match m.journal with
     | J_play (p', c) :: rest when p' = p -> m.journal <- J_play (p, c + 1) :: rest
     | j -> m.journal <- J_play (p, 1) :: j);
    p
  end

(* the keys held down (STICK, STRIG), asked at every frame: as TIMER *)
let get_held m =
  if going_back m && m.back_pos < Array.length m.back then begin
    match m.back.(m.back_pos) with
    | J_held (b, n) ->
      if n > 1 then m.back.(m.back_pos) <- J_held (b, n - 1) else m.back_pos <- m.back_pos + 1;
      (match m.journal with
       | J_held (b', c) :: rest when b' = b -> m.journal <- J_held (b, c + 1) :: rest
       | j -> m.journal <- J_held (b, 1) :: j);
      b
    | _ -> diverged ()
  end else begin
    let b = m.host.held () in
    (match m.journal with
     | J_held (b', c) :: rest when b' = b -> m.journal <- J_held (b, c + 1) :: rest
     | j -> m.journal <- J_held (b, 1) :: j);
    b
  end

(* STICK(0): the arrows held, as the MSX's joystick: 0 none, 1 up, then
   clockwise to 8 up and left; opposite arrows cancel *)
let stick_of b =
  let v = (if b land 1 <> 0 then -1 else 0) + (if b land 4 <> 0 then 1 else 0)
  and h = (if b land 8 <> 0 then -1 else 0) + (if b land 2 <> 0 then 1 else 0) in
  match v, h with
  | 0, 0 -> 0 | -1, 0 -> 1 | -1, 1 -> 2 | 0, 1 -> 3 | 1, 1 -> 4
  | 1, 0 -> 5 | 1, -1 -> 6 | 0, -1 -> 7 | _ -> 8

(* an answer from outside (ASK$, HTTP$, CALL): [live] asks, and raises
   Value.Error with the message to show, or Interrupted *)
let answer m key what live =
  match outside m (fun () ->
      match live () with
      | a -> J_answer (key, Ok a, what, m.stmt_loc)
      | exception Value.Error e -> J_answer (key, Error e, what, m.stmt_loc)
      | exception Interrupted -> J_interrupted) with
  | J_answer (k, res, _, _) when k = key -> (match res with Ok a -> a | Error e -> fail e)
  | J_interrupted -> raise Interrupted
  | _ -> diverged ()

let randomize m =
  if going_back m then
    match outside m (fun () -> diverged ()) with
    | J_seed st -> Random.set_state (Random.State.copy st)
    | _ -> diverged ()
  else begin
    Random.self_init ();
    m.journal <- J_seed (Random.get_state ()) :: m.journal
  end

(* {2 Tasks (phase 4, "Tasks")}

   Each task is an OCaml domain with a machine of its own, the program
   compiled again for it: its variables are its own, its GLOBALs too.
   Tasks talk only with messages, which are copies: a mailbox for each,
   behind the group's lock. The machine (the screen, the keys, the sound,
   the window) is one: while tasks run, its host is called one task at a
   time, under [machine_lock], which the window lets go while it waits
   ([released]). A task's Break, STOP or error is the program's: task 0
   stops (or fails) and shows it, the other tasks wait until it goes on
   (or ends). *)

exception Task_end                      (* the program ended: a task stops where it is *)

let max_tasks = 16
let max_waiting = 1000                  (* messages in a mailbox: past them SEND waits *)

type message = Msg of Value.t | Lost_link    (* a link gone: RECEIVE's error *)

type link_state = {
  l : link;
  owner : int;                          (* the task that made it: its mailbox, its end *)
  send_lock : Mutex.t;
  mutable lost : bool;
  mutable closed : bool;
}

type group = {
  glock : Mutex.t;
  boxes : (int, message Queue.t) Hashtbl.t;   (* by task: those running, and 0 *)
  links : (int, link_state) Hashtbl.t;        (* by number, as tasks *)
  mutable readers : unit Domain.t list;       (* a link's: its lines into its owner's mailbox *)
  mutable next_task : int;
  mutable live : int;
  mutable domains : unit Domain.t list;
  mutable ended : bool;
  mutable paused : bool;                (* task 0 at Ready., in a stop *)
  mutable resumes : int;                (* the stops task 0 has left *)
  mutable break_at : loc option;        (* a task's Break, for task 0 to show *)
  mutable failure : (string * loc option) option;   (* a task's error, for task 0 to give *)
  plain : host;                         (* task 0's host, without the lock *)
  program_m : t;                        (* task 0's machine: the session's permissions and limits *)
}

let tasks : group option Atomic.t = Atomic.make None
let task_key = Domain.DLS.new_key (fun () -> 0)        (* the task this domain runs *)
let machine_lock = Mutex.create ()
let holding = Domain.DLS.new_key (fun () -> ref false)

let tasks_on () = match Atomic.get tasks with Some _ -> true | None -> false

(* the machine's host called, alone, while tasks run (again inside: free) *)
let with_machine f =
  let h = Domain.DLS.get holding in
  if !h || not (tasks_on ()) then f ()
  else begin
    Mutex.lock machine_lock;
    h := true;
    match f () with
    | v -> h := false; Mutex.unlock machine_lock; v
    | exception e -> h := false; Mutex.unlock machine_lock; raise e
  end

(* a wait inside the host's call (a key, a sleep, the network): the
   machine left to the other tasks meanwhile *)
let released f =
  let h = Domain.DLS.get holding in
  if not !h then f ()
  else begin
    h := false;
    Mutex.unlock machine_lock;
    Fun.protect ~finally:(fun () -> Mutex.lock machine_lock; h := true) f
  end

let locked (h : host) =
  let w f = with_machine f in
  { h with
    print = (fun s -> w (fun () -> h.print s));
    column = (fun () -> w h.column);
    input = (fun () -> w h.input);
    poll = (fun () -> w h.poll);
    command = (fun k a -> w (fun () -> h.command k a));
    point = (fun x y -> w (fun () -> h.point x y));
    inkey = (fun () -> w h.inkey);
    held = (fun () -> w h.held);
    playing = (fun k -> w (fun () -> h.playing k));
    query = (fun k a -> w (fun () -> h.query k a));
    ask = (fun s q t -> w (fun () -> h.ask s q t));
    http = (fun a b c d e -> w (fun () -> h.http a b c d e));
    request_safe = (fun s r -> w (fun () -> h.request_safe s r));
    call = (fun s r a t -> w (fun () -> h.call s r a t));
    confirm = (fun q -> w (fun () -> h.confirm q));
    services = (fun () -> w h.services);
    describe = (fun s -> w (fun () -> h.describe s));
    trace = (fun b -> w (fun () -> h.trace b)) }

(* whether this domain's task must stop what it waits for: task 0, for
   a task's Break or error; the others, for the program's stop or end *)
let tasks_wanted () =
  match Atomic.get tasks with
  | None -> false
  | Some g ->
    if Domain.DLS.get task_key = 0 then g.failure <> None || g.break_at <> None
    else g.ended || g.paused

let group_locked g f = Mutex.protect g.glock f

(* the machine the session's things are kept in: task 0's *)
let session m = match Atomic.get tasks with Some g when m.task_id > 0 -> g.program_m | _ -> m

(* the first task: the group, and the host under the lock *)
let ensure_group m =
  match Atomic.get tasks with
  | Some g -> g
  | None ->
    let g = { glock = Mutex.create (); boxes = Hashtbl.create 16; links = Hashtbl.create 4; readers = [];
              next_task = 1; live = 0; domains = [];
              ended = false; paused = false; resumes = 0; break_at = None; failure = None;
              plain = m.host; program_m = m } in
    Hashtbl.replace g.boxes 0 (Queue.create ());
    m.host <- locked m.host;
    Atomic.set tasks (Some g);
    g

(* the links a task made, closed when it ends (the other machine's
   RECEIVE then gives "Link lost") *)
let close_links g which =
  let ls = group_locked g (fun () ->
      Hashtbl.fold (fun _ ls acc -> if which ls && not ls.closed then (ls.closed <- true; ls :: acc) else acc) g.links []) in
  List.iter (fun ls -> try ls.l.close () with _ -> ()) ls

(* a link's reader: its lines, as values, into its owner's mailbox *)
let link_reader g ls sleep =
  let deliver e =
    let rec go () =
      match group_locked g (fun () ->
          if g.ended || ls.closed then `Done
          else match Hashtbl.find_opt g.boxes ls.owner with
            | Some q when Queue.length q >= max_waiting -> `Full
            | Some q -> Queue.add e q; `Done
            | None -> `Done) with
      | `Full -> sleep 0.005; go ()
      | `Done -> () in
    go () in
  let rec go () =
    if not (group_locked g (fun () -> g.ended || ls.closed)) then
      match ls.l.recv_line 0.2 with
      | None -> go ()
      | Some line ->
        (match Value.of_wire line with
         | v -> deliver (Msg v); go ()
         | exception _ -> ls.lost <- true; deliver Lost_link)
      | exception _ -> ls.lost <- true; deliver Lost_link in
  go ()

(* the program's end (task 0's): the tasks stop, and are waited for *)
let end_tasks m =
  match Atomic.get tasks with
  | Some g when g.program_m == m ->
    group_locked g (fun () -> g.ended <- true);
    let rec join () =
      match group_locked g (fun () -> let d = g.domains in g.domains <- []; d) with
      | [] -> ()
      | ds -> List.iter Domain.join ds; join () in
    join ();
    close_links g (fun _ -> true);
    List.iter Domain.join (group_locked g (fun () -> let r = g.readers in g.readers <- []; r));
    m.host <- g.plain;
    Atomic.set tasks None
  | _ -> ()

(* a task, while task 0 is at Ready.: until it goes on, or the program ends *)
let pause_here m g r0 =
  let rec go () =
    let ended, resumes = group_locked g (fun () -> (g.ended, g.resumes)) in
    if ended then raise Task_end
    else if resumes = r0 then (m.host.sleep 0.01; go ()) in
  go ()

(* a task, between its statements and in its waits *)
let task_check m =
  match Atomic.get tasks with
  | None -> raise Task_end
  | Some g ->
    match group_locked g (fun () -> if g.ended then None else Some (g.paused, g.resumes)) with
    | None -> raise Task_end
    | Some (true, r0) -> pause_here m g r0
    | Some (false, _) -> ()

(* a task's stop (BREAK, STOP, Esc in its wait): the program's, shown by task 0 *)
let task_break m loc =
  match Atomic.get tasks with
  | None -> raise Task_end
  | Some g ->
    let r0 = group_locked g (fun () ->
        if g.ended then raise Task_end;
        if not g.paused && g.break_at = None then
          g.break_at <- Some (match loc with Some l -> l | None -> { (loc_at 0 None) with task = m.task_id });
        g.resumes) in
    pause_here m g r0

(* a stop of task 0 at Ready.: a task's error given instead, a task's
   Break shown instead; the tasks wait meanwhile *)
let live_stop m kind ~inside loc =
  match Atomic.get tasks with
  | Some g when m.task_id = 0 ->
    let failure, asked = group_locked g (fun () ->
        let f = g.failure and b = g.break_at in
        g.break_at <- None;
        if f = None then g.paused <- true;
        (f, b)) in
    (match failure with Some (msg, l) -> raise (Basic_error (msg, l)) | None -> ());
    let kind, loc = match asked with Some l -> (Stop_break, Some l) | None -> (kind, loc) in
    m.stopping <- kind;
    m.stop_inside <- inside;
    Fun.protect ~finally:(fun () -> group_locked g (fun () -> g.paused <- false; g.resumes <- g.resumes + 1))
      (fun () -> m.host.on_break loc)
  | _ ->
    m.stopping <- kind;
    m.stop_inside <- inside;
    m.host.on_break loc

(* task 0's look at the machine: Esc, or a task's Break or error *)
let poll_machine m = m.host.poll () || tasks_wanted ()

(* in a wait (RECEIVE, SEND to a full mailbox): what stops it *)
let waiting m =
  if m.task_id > 0 then task_check m
  else if poll_machine m then raise Interrupted

(* a stop: at Ready., or, going back, the one the run had there *)
let stop ?ctx m kind ~inside loc =
  m.stop_ctx <- ctx;
  if going_back m then begin
    match (if m.back_pos < Array.length m.back then Some m.back.(m.back_pos) else None) with
    | Some (J_stop s) when s.inside = inside && s.at = m.steps ->
      m.back_pos <- m.back_pos + 1;
      m.journal <- J_stop s :: m.journal;
      m.apply_stop s
    | _ -> diverged ()
  end
  else if m.task_id > 0 then task_break m loc
  else live_stop m kind ~inside loc

(* going back, at a statement's start: the stops the run had here, then
   whether this is the statement wanted (or Esc) *)
let back_at_start ?ctx m loc =
  let rec stops () =
    if m.back_pos < Array.length m.back then
      match m.back.(m.back_pos) with
      | J_stop s when (not s.inside && s.at = m.steps) || (s.inside && (s.at = m.steps + 1 || s.at = m.steps)) ->
        m.back_pos <- m.back_pos + 1;
        m.journal <- J_stop s :: m.journal;
        m.stop_ctx <- ctx;
        m.apply_stop s;
        (* Esc inside a statement: it was started once more than it ran *)
        if s.inside then m.steps <- m.steps + 1;
        stops ()
      | _ -> () in
  stops ();
  if m.steps >= m.back_to || m.interrupt then begin
    let rest = Array.sub m.back m.back_pos (Array.length m.back - m.back_pos) in
    m.back_to <- -1;
    m.back <- [||];
    (* what was gone back over: not undone, said; the answers kept *)
    let seen = Hashtbl.create 8 in
    m.undone <- [];
    m.future <- [];
    Array.iter (function
        | J_answer (key, res, what, where) ->
          if not (Hashtbl.mem seen (what, where)) then begin
            Hashtbl.replace seen (what, where) ();
            m.undone <- (what, where) :: m.undone
          end;
          if what <> "CALL" then m.future <- { key; shown = ""; result = res } :: m.future
        | _ -> ()) rest;
    m.undone <- List.rev m.undone;
    m.future <- List.rev m.future;
    let esc = m.interrupt in
    m.interrupt <- false;
    stop ?ctx m (if esc then Stop_break else Stop_step) ~inside:false loc
  end

let rec eval m (f : frame) (e : cexpr) : Value.t =
  match e with
  | CLit v -> v
  | CVar (v, name) ->
    let x = (match v with Global r -> !r | Local i -> f.locals.(i)) in
    if x == Value.Unset then failf "%s has no value" name else x
  | CIndex (a, i) ->
    let c = eval m f a in
    get_index c (eval m f i)
  | CField (a, k) -> get_key (eval m f a) k
  | CBuiltin (name, args) -> builtin m f name args
  | CCall (p, args) ->
    let vs = Array.map (fun a -> Value.share (eval m f a)) args in
    (match call m p vs with
     | Some v -> v
     | None -> failf "%s ended without RETURN" p.pname)
  | CNeg a -> Value.Num (Number.neg (num (eval m f a)))
  | CNot a -> Value.Bool (not (truth (eval m f a)))
  | CAnd (a, b) -> Value.Bool (truth (eval m f a) && truth (eval m f b))
  | COr (a, b) -> Value.Bool (truth (eval m f a) || truth (eval m f b))
  | CBin (op, a, b) ->
    let x = eval m f a in
    let y = eval m f b in
    binop op x y
  | CList items -> Value.new_list (Array.map (fun a -> Value.share (eval m f a)) items)
  | CDict kvs ->
    let d = Value.new_dict () in
    Array.iter (fun (k, v) ->
        let k = str (eval m f k) in
        Value.dict_set d k (Value.share (eval m f v))) kvs;
    Value.Dict d

and binop op x y =
  match op, x, y with
  | OAdd, Value.Num a, Value.Num b -> Value.Num (Number.add a b)
  | OAdd, Value.Str a, Value.Str b -> Value.Str (Value.check_text (a ^ b))
  | OAdd, Value.List a, Value.List b ->
    if a.len + b.len > Value.max_elements then Value.too_large ();
    Value.new_list (Array.map Value.share (Array.append (Value.list_items a) (Value.list_items b)))
  | OAdd, _, _ -> Value.type_mismatch ()
  | OSub, _, _ -> Value.Num (Number.sub (num x) (num y))
  | OMul, _, _ -> Value.Num (Number.mul (num x) (num y))
  | ODiv, _, _ -> Value.Num (Number.div (num x) (num y))
  | OIDiv, _, _ -> Value.Num (Number.int_div (num x) (num y))
  | OMod, _, _ -> Value.Num (Number.modulo (num x) (num y))
  | OPow, _, _ -> Value.Num (Number.pow (num x) (num y))
  | OEq, _, _ -> Value.Bool (Value.equal x y)
  | ONe, _, _ -> Value.Bool (not (Value.equal x y))
  | OLt, _, _ -> Value.Bool (Value.order x y < 0)
  | OGt, _, _ -> Value.Bool (Value.order x y > 0)
  | OLe, _, _ -> Value.Bool (Value.order x y <= 0)
  | OGe, _, _ -> Value.Bool (Value.order x y >= 0)

and builtin m f name args =
  let arg i = eval m f args.(i) in
  let n = Array.length args in
  let numf g = Value.Num (g (num (arg 0))) in
  match name with
  | "ABS" -> numf Number.abs
  | "SGN" -> numf Number.sgn
  | "INT" -> numf Number.floor
  | "FIX" -> numf Number.fix
  | "ROUND" ->
    if n = 1 then numf Number.round
    else let x = num (arg 0) in Value.Num (Number.round_to x (int_arg "Decimals" (arg 1)))
  | "SQR" -> numf Number.sqr
  | "SIN" | "COS" | "TAN" | "ATN" | "LOG" | "EXP" -> numf (Number.func name)
  | "PI" -> Value.Num Number.pi
  | "RND" ->
    if n = 0 then Value.Num (Number.of_float (Random.float 1.))
    else begin
      let k = int_arg "RND of" (arg 0) in
      if k < 1 then fail "Out of domain in RND";
      Value.Num (Number.of_int (1 + Random.int (min k 0x3FFFFFFF)))
    end
  | "APPROX" -> numf Number.approx
  | "EXACT" -> numf Number.exact
  | "CLOSE" -> let a = num (arg 0) in let b = num (arg 1) in Value.Bool (Number.close a b (num (arg 2)))
  | "BITAND" | "BITOR" | "BITXOR" ->
    let a = num (arg 0) in
    Value.Num (Number.bit (String.sub name 3 (String.length name - 3)) a (num (arg 1)))
  | "LEN" ->
    (match arg 0 with
     | Value.Str s -> Value.Num (Number.of_int (Value.Utf8.length s))
     | Value.List l -> Value.Num (Number.of_int l.len)
     | Value.Dict d -> Value.Num (Number.of_int d.dlen)
     | _ -> Value.type_mismatch ())
  | "MID$" ->
    let s = str (arg 0) in
    let start = int_arg "Position" (arg 1) in
    if start < 1 then fail "Out of domain in MID$";
    let count = if n = 3 then int_arg "Count" (arg 2) else max_int in
    if count < 0 then fail "Out of domain in MID$";
    Value.Str (Value.Utf8.sub s (start - 1) (min count (Value.Utf8.length s)))
  | "LEFT$" ->
    let s = str (arg 0) in
    let k = int_arg "Count" (arg 1) in
    if k < 0 then fail "Out of domain in LEFT$";
    Value.Str (Value.Utf8.sub s 0 k)
  | "RIGHT$" ->
    let s = str (arg 0) in
    let k = int_arg "Count" (arg 1) in
    if k < 0 then fail "Out of domain in RIGHT$";
    let l = Value.Utf8.length s in
    Value.Str (Value.Utf8.sub s (max 0 (l - k)) k)
  | "INSTR" ->
    let s = str (arg 0) in
    let w = str (arg 1) in
    let start = if n = 3 then int_arg "Position" (arg 2) else 1 in
    if start < 1 then fail "Out of domain in INSTR";
    Value.Num (Number.of_int (Value.Utf8.find s w start))
  | "UPPER$" -> Value.Str (map_case upper_char (str (arg 0)))
  | "LOWER$" -> Value.Str (map_case lower_char (str (arg 0)))
  | "STR$" -> Value.Str (Number.to_string (num (arg 0)))
  | "VAL" ->
    let s = str (arg 0) in
    (match Number.of_string s with
     | Some x -> Value.Num x
     | None -> failf "Not a number: %s" (Value.quote s))
  | "FRAC$" -> Value.Str (Number.frac_string (num (arg 0)))
  | "CHR$" -> Value.Str (Value.Utf8.of_code (int_arg "Code" (arg 0)))
  | "ASC" -> Value.Num (Number.of_int (Value.Utf8.code (str (arg 0))))
  | "STRING$" ->
    let k = int_arg "Count" (arg 0) in
    let s = str (arg 1) in
    if k < 0 then fail "Out of domain in STRING$";
    if k > 0 && Value.Utf8.length s > Value.max_text / k then failf "Too large (%d characters)" Value.max_text;
    let b = Buffer.create (k * String.length s) in
    for _ = 1 to k do Buffer.add_string b s done;
    Value.Str (Buffer.contents b)
  | "HAS" ->
    (match arg 0 with
     | Value.Dict d -> Value.Bool (Value.dict_find d (str (arg 1)) <> None)
     | _ -> Value.type_mismatch ())
  | "KEYS" ->
    (match arg 0 with
     | Value.Dict d -> Value.new_list (Array.init d.dlen (fun i -> Value.Str d.keys.(i)))
     | _ -> Value.type_mismatch ())
  | "JSON" -> Value.of_json (str (arg 0))
  | "JSON$" -> Value.Str (Value.to_json (arg 0))
  | "POINT" ->
    let x = Number.to_int_round (num (arg 0)) in
    let y = Number.to_int_round (num (arg 1)) in
    Value.Num (Number.of_int (m.host.point x y))
  | "INKEY$" -> if m.task_id > 0 then fail "Only the program reads the keys"; Value.Str (get_inkey m)
  | "STICK" | "STRIG" ->
    (* 0 the keyboard (the arrows, space); 1 and 2 the MSX's joystick
       ports, with nothing plugged in *)
    let k = int_arg name (arg 0) in
    if k < 0 || k > (if name = "STICK" then 2 else 4) then failf "Out of domain in %s" name;
    if m.task_id > 0 then fail "Only the program reads the keys";
    if k <> 0 then (if name = "STICK" then Value.Num (Number.of_int 0) else Value.Bool false)
    else begin
      let b = get_held m in
      if name = "STICK" then Value.Num (Number.of_int (stick_of b)) else Value.Bool (b land 16 <> 0)
    end
  | "ASK$" ->
    let q = str (arg 0) in
    let timeout = if n = 2 then Number.to_float (num (arg 1)) else 60. in
    if timeout <= 0. then fail "Out of domain in ASK$";
    Value.Str (answer m ("ASK " ^ q) "ASK$" (fun () -> exchange m ("ASK " ^ q) q (fun () -> ask_model m q timeout)))
  | "HTTP$" ->
    let url = str (arg 0) in
    let body = if n >= 2 then Some (str (arg 1)) else None in
    let headers = if n = 3 then (match arg 2 with
        | Value.Dict d -> List.init d.dlen (fun i -> (d.keys.(i), str d.vals.(i)))
        | _ -> Value.type_mismatch ()) else [] in
    Value.Str (http m url body headers)
  | "CALL" -> call_service m (Array.to_list (Array.map (eval m f) args))
  | "ERR$" -> Value.Str (match m.caught with Some (msg, _) -> msg | None -> "")
  | "ERL" ->
    Value.Num (Number.of_int (match m.caught with
        | Some (_, Some { number = Some k; _ }) -> k
        | Some (_, Some { line; _ }) -> line
        | _ -> 0))
  | "TIMER" ->
    (* exact, to the millisecond: a difference of two prints as it is *)
    Value.Num (Number.round_to (Number.exact (Number.of_float (get_timer m))) 3)
  | "TASK" -> Value.Num (Number.of_int m.task_id)
  | "PARENT" -> Value.Num (Number.of_int m.parent_id)
  | "RECEIVE" ->
    let timeout = if n = 1 then Some (Number.to_float (num (arg 0))) else None in
    (match timeout with Some t when t < 0. -> fail "Out of domain in RECEIVE" | _ -> ());
    receive m timeout
  | "SPAWN" -> let name = str (arg 0) in spawn m name (Array.init (n - 1) (fun i -> arg (i + 1)))
  | "LINK" -> link m (if n = 1 then Some (str (arg 0)) else None)
  | "XSIZE" | "YSIZE" -> m.host.query name []
  | "HIT" -> m.host.query name [ arg 0 ]
  | "PLAY" ->
    let k = int_arg "PLAY" (arg 0) in
    if k < 0 || k > 3 then fail "Out of domain in PLAY";
    Value.Bool (get_play m k)
  | _ -> failf "No function %s" name

(* {2 Assigning} *)

and get_var f = function Global r -> !r | Local i -> f.locals.(i)
and set_var f v x = match v with Global r -> r := x | Local i -> f.locals.(i) <- x

(* a structure that this place may change: its own copy if it is shared *)
and writable v =
  match v with
  | Value.List l when l.shared -> Value.List (Value.copy_list l)
  | Value.Dict d when d.dshared -> Value.Dict (Value.copy_dict d)
  | v -> v

and check_type text v =
  match text, v with
  | true, (Value.Str _ | Value.List _) -> ()
  | false, Value.Str _ -> Value.type_mismatch ()
  | true, _ -> Value.type_mismatch ()
  | false, _ -> ()

and assign m f (lv : lvalue) (x : Value.t) =
  match lv.path with
  | [] -> check_type lv.text x; set_var f lv.root (Value.share x)
  | path ->
    if lv.text then (match x with Value.Str _ -> () | _ -> Value.type_mismatch ());
    (* the indices first, left to right *)
    let keys = List.map (function
        | AIdx e -> eval m f e
        | AKey k -> Value.Str k) path in
    let root = get_var f lv.root in
    if root == Value.Unset then failf "%s has no value" lv.rname;
    let root = writable root in
    set_var f lv.root root;
    let rec go container keys =
      match keys with
      | [] -> ()
      | [ k ] -> store container k (Value.share x)
      | k :: rest ->
        let child = writable (get_index container k) in
        store container k child;
        go child rest in
    go root keys

and store container k v =
  match container, k with
  | Value.List l, Value.Num _ ->
    let i = int_arg "Index" k in
    if i < 1 || i > l.len then index_error i l.len;
    l.items.(i - 1) <- v
  | Value.Dict d, Value.Str key -> Value.dict_set d key v
  | _ -> Value.type_mismatch ()

(* the structure at a place, ready to be changed (APPEND, REMOVE) *)
and place m f (lv : lvalue) : Value.t =
  let keys = List.map (function AIdx e -> eval m f e | AKey k -> Value.Str k) lv.path in
  let root = get_var f lv.root in
  if root == Value.Unset then failf "%s has no value" lv.rname;
  let root = writable root in
  set_var f lv.root root;
  List.fold_left (fun container k ->
      let child = writable (get_index container k) in
      store container k child;
      child) root keys

(* {2 Calls} *)

and call m (p : proc) (args : Value.t array) : Value.t option =
  if m.depth >= m.max_depth then failf "Too deep (%d calls)" m.max_depth;
  let f = { locals = Array.make (max 1 p.nlocals) Value.Unset;
            loops = Array.init p.nloops (fun _ -> { limit = Number.zero; step = Number.zero; items = [||]; pos = 0 });
            gosubs = []; ngosubs = 0 } in
  Array.iteri (fun i (slot, text) ->
      check_type text args.(i);
      f.locals.(slot) <- args.(i)) p.params;
  m.depth <- m.depth + 1;
  Fun.protect ~finally:(fun () -> m.depth <- m.depth - 1) (fun () -> exec m p f 0)

(* {2 The loop} *)

and exec m (p : proc) (f : frame) (start : int) : Value.t option =
  let code = p.code and locs = p.locs in
  let n = Array.length code in
  let pc = ref start in
  let result = ref None in
  let running = ref true in
  (* a program's statements are counted (the debugger), and Esc is heard
     at their start; a line typed at Ready. hears it anywhere *)
  let starts = p.starts in
  let counted = Array.length starts = n in
  while !running && !pc < n do
    m.budget <- m.budget - 1;
    if m.budget <= 0 then begin
      m.budget <- 1000;
      if m.task_id > 0 then task_check m
      else if poll_machine m then m.interrupt <- true
    end;
    let at = !pc in
    if counted then begin
      if starts.(at) then begin
        let loc = locs.(at) in
        let ctx = (p, f) in
        if going_back m then back_at_start ~ctx m loc
        else if m.interrupt then (m.interrupt <- false; stop ~ctx m Stop_break ~inside:false loc)
        else if m.steps = m.stop_at then stop ~ctx m Stop_step ~inside:false loc
        else if Hashtbl.length m.breaks > 0
             && (match loc with Some l -> l.stmt = 0 && Hashtbl.mem m.breaks l.line | None -> false)
        then stop ~ctx m Stop_point ~inside:false loc;
        m.steps <- m.steps + 1;
        m.stmt_loc <- loc
      end
    end else if m.interrupt then begin
      m.interrupt <- false;
      live_stop m Stop_break ~inside:false locs.(at)
    end;
    pc := at + 1;
    (try
       match code.(at) with
       | INop -> ()
       | IJump t -> pc := t
       | IJump_unless (c, t) -> if not (truth (eval m f c)) then pc := t
       | IAssign (lv, e) -> assign m f lv (eval m f e)
       | IPrint items -> print_items m f items
       | IInput (prompt, lvs) -> input m f prompt lvs
       | IFor_init (lv, a, b, s, loop, exit) ->
         let a = num (eval m f a) in
         let b = num (eval m f b) in
         let s = match s with Some s -> num (eval m f s) | None -> Number.one in
         let l = f.loops.(loop) in
         l.limit <- b; l.step <- s;
         assign m f lv (Value.Num a);
         if past a b s then pc := exit
       | IFor_next (lv, loop, body) ->
         let l = f.loops.(loop) in
         let v = num (get_var f lv.root) in
         let v = Number.add v l.step in
         assign m f lv (Value.Num v);
         if not (past v l.limit l.step) then pc := body
       | IEach_init (lv, src, loop, exit) ->
         let items = match eval m f src with
           | Value.List l -> Array.map Value.share (Value.list_items l)
           | Value.Dict d -> Array.init d.dlen (fun i -> Value.Str d.keys.(i))
           | Value.Str s -> Array.of_list (List.map (fun c -> Value.Str c) (Value.Utf8.chars s))
           | _ -> Value.type_mismatch () in
         let l = f.loops.(loop) in
         l.items <- items; l.pos <- 0;
         if Array.length items = 0 then pc := exit
         else assign m f lv items.(0)
       | IEach_next (lv, loop, body) ->
         let l = f.loops.(loop) in
         l.pos <- l.pos + 1;
         if l.pos < Array.length l.items then begin
           assign m f lv l.items.(l.pos);
           pc := body
         end else l.items <- [||]
       | IGosub t ->
         if f.ngosubs >= m.max_gosubs then failf "GOSUB too deep (%d)" m.max_gosubs;
         f.gosubs <- !pc :: f.gosubs;
         f.ngosubs <- f.ngosubs + 1;
         pc := t
       | IReturn ->
         (match f.gosubs with
          | r :: rest -> f.gosubs <- rest; f.ngosubs <- f.ngosubs - 1; pc := r
          | [] -> fail "RETURN without GOSUB")
       | IReturn_value e ->
         (match e with
          | CLit Value.Unset -> failf "%s ended without RETURN" p.pname
          | _ -> ());
         let v = eval m f e in
         if p.is_function then begin
           if is_text_name p.pname then (match v with Value.Str _ -> () | _ -> Value.type_mismatch ())
           else (match v with Value.Str _ -> Value.type_mismatch () | _ -> ())
         end;
         result := Some (Value.share v);
         running := false
       | IExit_proc -> running := false
       | IOn (e, gosub, targets) ->
         let k = int_arg "ON" (eval m f e) in
         if k >= 1 && k <= Array.length targets then begin
           if gosub then begin
             if f.ngosubs >= m.max_gosubs then failf "GOSUB too deep (%d)" m.max_gosubs;
             f.gosubs <- !pc :: f.gosubs;
             f.ngosubs <- f.ngosubs + 1
           end;
           pc := targets.(k - 1)
         end
       | ICall (q, args) ->
         let vs = Array.map (fun a -> Value.share (eval m f a)) args in
         ignore (call m q vs)
       | IDim ds ->
         Array.iter (fun (lv, sizes) ->
             let sizes = Array.to_list (Array.map (fun e -> int_arg "Size" (eval m f e)) sizes) in
             set_var f lv.root (make_dim sizes lv.text)) ds
       | IAppend (lv, e) ->
         let x = eval m f e in
         (match place m f lv with
          | Value.List l ->
            if lv.text then (match x with Value.Str _ -> () | _ -> Value.type_mismatch ());
            Value.list_append l (Value.share x)
          | _ -> Value.type_mismatch ())
       | IRemove (lv, e) ->
         let k = eval m f e in
         (match place m f lv, k with
          | Value.List l, Value.Num _ ->
            let i = int_arg "Index" k in
            if i < 1 || i > l.len then index_error i l.len;
            Value.list_remove l i
          | Value.Dict d, Value.Str key -> Value.dict_remove d key
          | _ -> Value.type_mismatch ())
       | IRead lvs -> Array.iter (fun lv -> read_data m f lv) lvs
       | IRestore d -> m.data_pos <- d
       | IEnd -> raise End_program
       | IStop -> stop ~ctx:(p, f) m Stop_break ~inside:false locs.(at)
       | IDigits e ->
         let d = int_arg "DIGITS" (eval m f e) in
         if d < 0 || d > 1000 then fail "Out of domain in DIGITS";
         Number.digits := d
       | IRandomize None -> randomize m
       | IRandomize (Some e) -> Random.init (Number.to_int_round (num (eval m f e)))
       | ICommand (k, args) ->
         let vs = Array.to_list (Array.map (eval m f) args) in
         command m k vs
     with
     | Value.Error msg | Number.Error msg -> caught_or_raise m p f at pc msg locs.(at)
     | Basic_error (msg, loc) -> caught_or_raise m p f at pc msg loc
     | Interrupted ->
       (* the operation dropped: CONT runs the statement again *)
       m.interrupt <- false;
       if counted then stop ~ctx:(p, f) m Stop_break ~inside:true locs.(at)
       else (m.stop_ctx <- None; live_stop m Stop_break ~inside:true locs.(at));
       pc := at)
  done;
  !result

(* an error at [at]: to the CATCH of the innermost TRY around it, or
   around a GOSUB still waiting for its RETURN (popped then); else on *)
and caught_or_raise m p f at pc msg loc =
  let inside pc' = Array.find_opt (fun (a, b, _) -> pc' >= a && pc' < b) p.tries in
  let rec look k = function
    | [] -> None
    | pc' :: rest ->
      (match inside pc' with
       | Some (_, _, h) -> Some (k, h)
       | None -> look (k + 1) rest) in
  match look 0 (at :: List.map (fun r -> r - 1) f.gosubs) with
  | Some (k, h) ->
    for _ = 1 to k do
      (match f.gosubs with _ :: rest -> f.gosubs <- rest | [] -> ());
      f.ngosubs <- f.ngosubs - 1
    done;
    m.caught <- Some (msg, loc);
    pc := h
  | None -> raise (Basic_error (msg, loc))

(* the statements the interpreter does itself; the others are the
   machine's *)
and command m k vs =
  match k, vs with
  (* going back: no waiting, no sound, no recorder *)
  | ("WAIT" | "SOUND" | "PLAY" | "BEEP" | "TRACE" | "FRAME"), _ when going_back m -> ()
  (* the music checked here: a mistake is an error wherever it runs *)
  | "PLAY", vs ->
    let n = List.length vs in
    if n < 1 || n > 3 then fail "PLAY takes 1 to 3 arguments";
    List.iter (function
        | Value.Str s -> (match Mml.check s with Some e -> fail e | None -> ())
        | _ -> Value.type_mismatch ()) vs;
    m.host.command "PLAY" vs
  | "RAISE", [ Value.Str s ] -> fail s
  | "RAISE", _ -> Value.type_mismatch ()
  | "LIMIT", [ q; t ] ->
    let q = int_arg "LIMIT" q and t = int_arg "LIMIT" t in
    if q < 0 || t < 0 then fail "Out of domain in LIMIT";
    m.max_questions <- q; m.max_tokens <- t
  | "LIMIT", _ -> fail "LIMIT questions, tokens"
  | "TRACE", [ Value.Bool on ] ->
    if on then begin
      if not m.tracing then (ignore (m.host.trace true); m.tracing <- true)
    end else if m.tracing then begin
      m.tracing <- false;
      m.host.print (m.host.trace false)
    end
  | "CALL", _ -> ignore (call_service m vs)
  | "SEND", [ t; v ] -> send m t v
  | "SEND", _ -> fail "SEND task, value"
  | "SPAWN", _ -> ()                    (* SPAWN NAME(...) alone: started as its argument was *)
  | "WAIT", [ Value.Num n ] when m.task_id > 0 ->
    (* a task's: a sleep, the window not looked at (its keys are the program's) *)
    let t = Number.to_float n in
    if t < 0. then fail "Out of domain in WAIT";
    let rec go left = if left > 0. then (task_check m; m.host.sleep (Float.min left 0.01); go (left -. 0.01)) in
    go t
  | "SERVICES", [] -> m.host.print (m.host.services ())
  | "DESCRIBE", [ Value.Str s ] -> m.host.print (m.host.describe s)
  | ("SERVICES" | "DESCRIBE"), _ -> Value.type_mismatch ()
  | _ -> m.host.command k vs

(* {2 The things of 2026} *)

(* asked first, once a run: "Allow the program to ..." *)
and permit m ~all ~set_all what words =
  let r = session m in
  if not (all () || List.mem what r.allowed || List.mem what r.granted || List.mem "*" r.granted) then
    match get_confirm m (Printf.sprintf "Allow the program to %s? (Y/N/A) " words) with
    | 'Y' -> r.allowed <- what :: r.allowed
    | 'A' -> set_all ()
    | _ -> failf "Not allowed: %s" what

(* an ASK$ or an HTTP$: from the record when replaying, else done and
   recorded *)
and exchange m key shown perform =
  match m.replay with
  | Some r ->
    if m.replay_pos >= Array.length r || r.(m.replay_pos).key <> key then
      failf "Not in the record: %s" (Value.quote shown);
    let e = r.(m.replay_pos) in
    m.replay_pos <- m.replay_pos + 1;
    (match e.result with Ok a -> a | Error msg -> fail msg)
  | None ->
    (* gone back over: the same question has the same answer *)
    let again = match m.future with
      | e :: rest when e.key = key -> m.future <- rest; Some e.result
      | _ :: _ -> m.future <- []; None
      | [] -> None in
    match (match again with Some (Ok a) -> a | Some (Error msg) -> fail msg | None -> perform ()) with
    | a -> m.record <- { key; shown; result = Ok a } :: m.record; a
    | exception Value.Error msg ->
      m.record <- { key; shown; result = Error msg } :: m.record;
      fail msg

and ask_model m ?(system = "") q timeout =
  let r = session m in
  if r.questions >= r.max_questions then failf "Model limit reached (%d questions)" r.max_questions;
  if r.tokens >= r.max_tokens then failf "Model limit reached (%d tokens)" r.max_tokens;
  r.questions <- r.questions + 1;
  let a, t = m.host.ask system q timeout in
  r.tokens <- r.tokens + t;
  a

and host_of url =
  let rest = match String.index_opt url ':' with
    | Some i when i + 3 <= String.length url && String.sub url i 3 = "://" ->
      String.sub url (i + 3) (String.length url - i - 3)
    | _ -> failf "Not a URL: %s" (Value.quote url) in
  let stop = ref (String.length rest) in
  String.iteri (fun i c -> if (c = '/' || c = ':' || c = '?') && i < !stop then stop := i) rest;
  String.lowercase_ascii (String.sub rest 0 !stop)

and http m url body headers =
  let host = host_of url in
  let r = session m in
  permit m ~all:(fun () -> r.all_hosts) ~set_all:(fun () -> r.all_hosts <- true) host ("reach " ^ host);
  let key = "HTTP " ^ url ^ (match body with Some b -> "\000" ^ b | None -> "") in
  answer m key "HTTP$" (fun () ->
      exchange m key url (fun () ->
          let meth = if body = None then "GET" else "POST" in
          let status, reason, text = m.host.http meth url body headers 60. in
          if status / 100 <> 2 then failf "HTTP %d %s" status reason;
          text))

and call_service m vs =
  let svc, req, args = match vs with
    | [ Value.Str s; Value.Str r ] -> (s, r, None)
    | [ Value.Str s; Value.Str r; a ] -> (s, r, Some a)
    | _ -> Value.type_mismatch () in
  let json = match args with
    | None -> "{}"
    | Some (Value.Dict _ as d) -> Value.to_json d
    | Some v -> "{\"value\":" ^ Value.to_json v ^ "}" in
  let what = svc ^ "/" ^ req in
  if not (m.host.request_safe svc req) then
    (let r = session m in
     permit m ~all:(fun () -> r.all_calls) ~set_all:(fun () -> r.all_calls <- true) what ("call " ^ what));
  Value.of_json (answer m ("CALL " ^ what ^ " " ^ json) "CALL" (fun () -> m.host.call svc req json 60.))

and past v limit step =
  let s = Number.compare step Number.zero in
  if s >= 0 then Number.compare v limit > 0 else Number.compare v limit < 0

and print_items m f items =
  let h = m.host in
  let n = Array.length items in
  let comma () = let c = h.column () in h.print (String.make (8 - (c mod 8)) ' ') in
  let ends () = if n = 0 || (match items.(n - 1) with PExpr _ -> true | _ -> false) then h.print "\n" in
  if not (tasks_on ()) then begin
    Array.iter (function
        | PExpr e -> h.print (Value.to_print (eval m f e))
        | PSemi -> ()
        | PComma -> comma ()) items;
    ends ()
  end else begin
    (* the values first, then the line at once: a PRINT is not cut by
       another task's *)
    let parts = Array.map (function PExpr e -> Some (Value.to_print (eval m f e)) | _ -> None) items in
    with_machine (fun () ->
        Array.iteri (fun i p ->
            match p, items.(i) with
            | Some t, _ -> h.print t
            | None, PComma -> comma ()
            | None, _ -> ()) parts;
        ends ())
  end

and input m f prompt lvs =
  if m.task_id > 0 then fail "Only the program reads the keys";
  let h = m.host in
  let rec ask () =
    h.print (match prompt with Some p -> p ^ "? " | None -> "? ");
    match get_input m with
    | None -> raise Interrupted
    | Some line ->
      let parts = if Array.length lvs = 1 then [ line ] else String.split_on_char ',' line in
      if List.length parts <> Array.length lvs then begin
        h.print (Printf.sprintf "%d values, separated by commas\n" (Array.length lvs));
        ask ()
      end else begin
        let values = List.map2 (fun (lv : lvalue) s ->
            if lv.text then Some (Value.Str s)
            else match Number.of_string s with
              | Some x -> Some (Value.Num x)
              | None -> None) (Array.to_list lvs) parts in
        if List.mem None values then begin
          h.print "Not a number, again\n";
          ask ()
        end else
          List.iteri (fun i v -> assign m f lvs.(i) (Option.get v)) values
      end in
  ask ()

and read_data m f (lv : lvalue) =
  match m.program with
  | None -> fail "Out of DATA"
  | Some p ->
    if m.data_pos >= Array.length p.data then fail "Out of DATA";
    let item, _ = p.data.(m.data_pos) in
    m.data_pos <- m.data_pos + 1;
    let v = match item with
      | Quoted s -> if lv.text then Value.Str s else Value.type_mismatch ()
      | Bare s ->
        if lv.text then Value.Str s
        else match Number.of_string s with
          | Some x -> Value.Num x
          | None -> failf "Not a number: %s" (Value.quote s) in
    assign m f lv v

(* {2 Tasks: SPAWN, SEND, RECEIVE} *)

(* RECEIVE: the next message, from anyone; [timeout]: NULL past it *)
and receive m timeout =
  let take () =
    match Atomic.get tasks with
    | None -> None
    | Some g ->
      group_locked g (fun () ->
          match Hashtbl.find_opt g.boxes m.task_id with
          | Some q when not (Queue.is_empty q) -> Some (Queue.pop q)
          | _ -> None) in
  let take () = match take () with
    | Some (Msg v) -> Some v
    | Some Lost_link -> fail "Link lost"
    | None -> None in
  (* going back over a run without tasks: no one sends; the wait an Esc
     stopped is stopped again *)
  if going_back m then (match timeout with Some _ -> Value.Null | None -> raise Interrupted)
  else begin
    let start = m.host.timer () and waited = ref 0. in
    let rec go () =
      match take () with
      | Some v -> v
      | None ->
        match timeout with
        | Some t when !waited >= t || m.host.timer () -. start >= t -> Value.Null
        | _ ->
          waiting m;
          let dt = match timeout with Some t -> Float.min 0.005 (t -. !waited) | None -> 0.005 in
          m.host.sleep dt;
          waited := !waited +. dt;
          go () in
    go ()
  end

(* SEND: a copy to the task's mailbox; to one that ended, dropped *)
and send m target v =
  let k = int_arg "Task" target in
  let v = Value.deep_copy v in
  if k = 0 then ignore (ensure_group (session m));
  let rec go () =
    let r = match Atomic.get tasks with
      | None -> `No
      | Some g ->
        group_locked g (fun () ->
            match Hashtbl.find_opt g.links k with
            | Some ls -> `Link ls
            | None ->
              match Hashtbl.find_opt g.boxes k with
              | Some q when Queue.length q >= max_waiting -> `Full
              | Some q -> Queue.add (Msg v) q; `Sent
              | None -> if k > 0 && k < g.next_task then `Sent else `No) in
    match r with
    | `Sent -> ()
    | `Link ls ->
      (* over the network: one line; a link that cannot is lost *)
      if ls.lost || ls.closed then fail "Link lost";
      (try Mutex.protect ls.send_lock (fun () -> ls.l.send_line (Value.to_wire v))
       with Value.Error _ | Sys_error _ | End_of_file | Failure _ -> ls.lost <- true; fail "Link lost")
    | `No -> failf "No task %d" k
    | `Full -> waiting m; m.host.sleep 0.005; go () in
  go ()

(* LINK: another machine's program, as a task: waited for (no address),
   or reached *)
and link m addr =
  let r = session m in
  let g = ensure_group r in
  let l = match addr with
    | Some a ->
      permit m ~all:(fun () -> r.all_hosts) ~set_all:(fun () -> r.all_hosts <- true) a ("link with " ^ a);
      m.host.link_to a
    | None ->
      if not (List.mem "links" r.allowed || List.mem "links" r.granted || List.mem "*" r.granted) then begin
        match get_confirm m "Allow another machine to link with this one? (Y/N) " with
        | 'Y' | 'A' -> r.allowed <- "links" :: r.allowed
        | _ -> fail "Not allowed: a link"
      end;
      let l = m.host.link_wait (fun () -> waiting m) (fun a ->
          m.host.print (Printf.sprintf "Waiting for a link on %s (Esc stops)\n" a)) in
      m.host.print (Printf.sprintf "Linked with %s\n" l.peer);
      l in
  let ls = { l; owner = m.task_id; send_lock = Mutex.create (); lost = false; closed = false } in
  let id = group_locked g (fun () ->
      let id = g.next_task in
      g.next_task <- id + 1;
      Hashtbl.replace g.links id ls;
      id) in
  let sleep = m.host.sleep in
  let d = Domain.spawn (fun () -> link_reader g ls sleep) in
  group_locked g (fun () -> g.readers <- d :: g.readers);
  let why = Some "the program made a LINK" in
  m.no_back <- why;
  r.no_back <- why;
  Value.Num (Number.of_int id)

(* SPAWN: the procedure in a domain of its own, on a machine of its own *)
and spawn m name args =
  let source = match m.program with Some p -> p.source | None -> failf "No SUB or FUNCTION %s" name in
  let g = ensure_group (session m) in
  let id = group_locked g (fun () ->
      if g.ended then raise Task_end;
      if g.live >= max_tasks then failf "Too many tasks (%d)" max_tasks;
      let id = g.next_task in
      g.next_task <- id + 1;
      g.live <- g.live + 1;
      Hashtbl.replace g.boxes id (Queue.create ());
      id) in
  (try
     let tm = create m.host in
     tm.task_id <- id;
     tm.parent_id <- m.task_id;
     tm.max_depth <- m.max_depth;
     tm.max_gosubs <- m.max_gosubs;
     Hashtbl.iter (fun l () -> Hashtbl.replace tm.breaks l ()) g.program_m.breaks;
     let prog = compile tm source in
     tm.program <- Some prog;
     let p = Hashtbl.find prog.procs name in
     let args = Array.map Value.deep_copy args in
     let d = Domain.spawn (fun () -> task_body g tm p args) in
     group_locked g (fun () -> g.domains <- d :: g.domains)
   with e ->
     group_locked g (fun () -> Hashtbl.remove g.boxes id; g.live <- g.live - 1);
     match e with
     | Failure _ -> failf "Too many tasks (%d)" max_tasks
     | e -> raise e);
  let why = Some "the program started a task" in
  m.no_back <- why;
  g.program_m.no_back <- why;
  Value.Num (Number.of_int id)

(* a task's life: its procedure, then its mailbox gone; an error is the
   program's *)
and task_body g tm p args =
  Domain.DLS.set task_key tm.task_id;
  Number.set_check (fun () -> task_check tm);
  let failed msg loc =
    group_locked g (fun () -> if g.failure = None && not g.ended then g.failure <- Some (msg, loc)) in
  (try task_check tm; ignore (call tm p args) with
   | Task_end | End_program | Interrupted -> ()
   | Basic_error (msg, loc) -> failed msg loc
   | Value.Error msg | Number.Error msg -> failed msg tm.stmt_loc
   | Stack_overflow -> failed (Printf.sprintf "Too deep (%d calls)" tm.max_depth) tm.stmt_loc
   | e -> failed (Printexc.to_string e) tm.stmt_loc);
  close_links g (fun ls -> ls.owner = tm.task_id);
  group_locked g (fun () -> Hashtbl.remove g.boxes tm.task_id; g.live <- g.live - 1)

let new_frame p =
  { locals = Array.make (max 1 p.nlocals) Value.Unset;
    loops = Array.init p.nloops (fun _ -> { limit = Number.zero; step = Number.zero; items = [||]; pos = 0 });
    gosubs = []; ngosubs = 0 }

let install_check m =
  Number.set_check (fun () ->
      if m.task_id > 0 then task_check m
      else if poll_machine m then raise Interrupted)

(* RUN: a clean state (no variables, the DATA from the start, the
   digits shown back to 10), then the program from its start *)
let run m (lines : string list) =
  Hashtbl.reset m.globals;
  m.data_pos <- 0;
  m.interrupt <- false;
  m.program <- None;
  Number.digits := 10;
  m.steps <- 0;
  m.stmt_loc <- None;
  m.no_back <- None;
  let prog = compile m lines in
  m.program <- Some prog;
  install_check m;
  m.depth <- 0;
  (* the program's end is its tasks' *)
  Fun.protect ~finally:(fun () -> end_tasks m) (fun () ->
      try ignore (exec m prog.main (new_frame prog.main) 0) with End_program -> ())

(* a line typed at Ready. (the program's procedures are there to call) *)
let run_line ?ctx m (s : string) =
  let p = compile_line ?ctx m m.program s in
  install_check m;
  (* at a stop in a procedure: its locals, its frame's own *)
  let f = match ctx with
    | Some ((sp : proc), sf) when sp.pname <> "" -> { (new_frame p) with locals = sf.locals }
    | _ -> new_frame p in
  let depth = m.depth in
  m.depth <- 0;
  (* tasks started by a line typed at Ready. end with it; at a stop, with
     the program *)
  let had = tasks_on () in
  Fun.protect ~finally:(fun () -> m.depth <- depth; if not had then end_tasks m) (fun () ->
      try ignore (exec m p f 0) with End_program -> ())
