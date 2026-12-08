(* The shell's language, run: the tree Syntax reads. Words (variables,
   $(...), $((...)), file names), the constructs, functions, redirections,
   and the built-ins that belong to the language. What touches the system
   (programs, the other built-ins) goes through the hooks below: the tests
   (tests/sh) run this on the host, next to dash.

   There is no fork: ( ) and $(...) run here, the shell's state put back
   after them. So do the parts of a pipe, one after the other, through a
   file, unless the hook [parallel] runs them side by side. *)

open Syntax

(* ---- where input comes from and output goes ---- *)

type reader = { path : string; text : string Lazy.t; mutable pos : int }
(* a pipe: [rest], read and not used yet, given back ([back]) before a
   program reads on; [fill] waits for more ("": the end) *)
type stream = { pipe : string; mutable rest : string; fill : unit -> string; back : string -> unit }
type input = Console | File of reader | Stream of stream
type output = Out | Err | Path of file             (* the shell's own 1 and 2, or a file *)
and file = { name : string; mutable ch : out_channel option;
             live : bool }                         (* a pipe: someone reads as we write *)
type io = { inp : input; out : output; err : output }

let default = { inp = Console; out = Out; err = Err }

(* what the shell's own commands write to; a file is open only while they
   write: closed before a program appends to it *)
let channel = function
  | Out -> stdout
  | Err -> stderr
  | Path f ->
    match f.ch with
    | Some c -> c
    | None ->
      let c = open_out_gen [ Open_wronly; Open_append; Open_creat; Open_binary ] 0o644 f.name in
      f.ch <- Some c; c
let settle = function
  | Out -> flush stdout
  | Err -> flush stderr
  | Path f ->
    let c = f.ch in
    f.ch <- None;
    Option.iter (fun c -> try close_out c with e -> close_out_noerr c; raise e) c
(* after each command of the shell's: what it wrote is seen at once *)
let said = function
  | Out -> flush stdout
  | Err -> flush stderr
  | Path { live = true; ch = Some c; _ } -> flush c
  | Path _ -> ()

(* all that is left to read *)
let rest_of_stream s =
  let b = Buffer.create 4096 in
  Buffer.add_string b s.rest; s.rest <- "";
  let rec go () = match s.fill () with "" -> () | t -> Buffer.add_string b t; go () in
  go (); Buffer.contents b

(* where a script's input comes from: a file or a pipe given to this sh *)
let base = ref default
let settle_io io = settle io.out; settle io.err

(* ---- the shell's state ---- *)

let vars : (string, string) Hashtbl.t = Hashtbl.create 16
let functions : (string, command * string) Hashtbl.t = Hashtbl.create 8
let positional = ref [||]                     (* $0 $1 ... *)
let last_status = ref 0
let last_background = ref 0                   (* $! *)
let errexit = ref false and nounset = ref false and xtrace = ref false
let on_exit = ref None                        (* trap '...' EXIT *)
let locals : (string * string option) list ref list ref = ref []   (* local, in each function running *)
let conditions = ref 0                        (* set -e does not act in an if's or a while's *)

(* ---- the hooks ---- *)

type hooks = {
  mutable program : background:bool -> string list -> (string * string) list -> io -> int;
  mutable builtin : string -> (string list -> io -> int) option;
  (* a pipe, or commands after &, as one process: Some status if taken *)
  mutable job : background:bool -> string -> io -> int option;
  (* a pipe's commands side by side: its status *)
  mutable parallel : (io -> pipeline -> int) option;
  mutable between : unit -> unit;             (* at each turn of a loop: Ctrl-C *)
  mutable line : unit -> string option;       (* read, from the shell's own input *)
  mutable temp : unit -> string;
  mutable null : string;                      (* what /dev/null is *)
  mutable dollar : unit -> int;               (* $$ *)
}
let hooks = {
  program = (fun ~background:_ _ _ _ -> 127);
  builtin = (fun _ -> None);
  job = (fun ~background:_ _ _ -> None);
  parallel = None;
  between = ignore;
  line = (fun () -> In_channel.input_line stdin);
  temp = (fun () -> Filename.temp_file "sh" "");
  null = "/dev/null";
  dollar = (fun () -> 0);
}

exception Break of int
exception Continue of int
exception Return of int
exception Exit of int
exception Failure_ of string                  (* the command fails, said: status 1 *)
exception Fatal of string                     (* so does the script: status 2 *)

let fail fmt = Printf.ksprintf (fun s -> raise (Failure_ s)) fmt
let fatal fmt = Printf.ksprintf (fun s -> raise (Fatal s)) fmt
let say_error io s = flush stdout; output_string (channel io.err) ("sh: " ^ s ^ "\n"); flush (channel io.err)

let is_set n = match n with
  | "?" | "#" | "$" | "0" | "-" | "PWD" -> true
  | "!" -> !last_background <> 0
  | "@" | "*" -> Array.length !positional > 1
  | _ -> match int_of_string_opt n with
    | Some k -> k < Array.length !positional
    | None -> Hashtbl.mem vars n

let arguments () = match Array.to_list !positional with _ :: l -> l | [] -> []

let ifs () = Option.value (Hashtbl.find_opt vars "IFS") ~default:" \t\n"

let get n = match n with
  | "?" -> string_of_int !last_status
  | "!" -> if !last_background = 0 then "" else string_of_int !last_background
  | "#" -> string_of_int (max 0 (Array.length !positional - 1))
  | "$" -> string_of_int (hooks.dollar ())
  | "-" -> (if !errexit then "e" else "") ^ (if !nounset then "u" else "") ^ (if !xtrace then "x" else "")
  | "@" | "*" ->
    let sep = match ifs () with "" -> "" | s -> String.make 1 s.[0] in
    String.concat sep (arguments ())
  | "PWD" -> Sys.getcwd ()
  | _ -> match int_of_string_opt n with
    | Some k -> if k < Array.length !positional then !positional.(k) else ""
    | None -> Option.value (Hashtbl.find_opt vars n) ~default:""

let set n v = if n <> "PWD" then Hashtbl.replace vars n v

(* what ( ), $(...) and a pipe's parts change is undone *)
let isolated f =
  let v = Hashtbl.copy vars and fn = Hashtbl.copy functions in
  let p = !positional and d = Sys.getcwd () and e = !errexit and u = !nounset and x = !xtrace
  and t = !on_exit in
  on_exit := None;
  let back () =
    Hashtbl.reset vars; Hashtbl.iter (Hashtbl.replace vars) v;
    Hashtbl.reset functions; Hashtbl.iter (Hashtbl.replace functions) fn;
    positional := p; errexit := e; nounset := u; xtrace := x; on_exit := t;
    (try Sys.chdir d with Sys_error _ -> ()) in
  Fun.protect ~finally:back f

(* ---- patterns: * ? [...] ---- *)

type atom = Any | Star | Is of char | Set of bool * (char * char) list

(* text and whether it was quoted: a quoted * is a * *)
let pattern pieces =
  let chars = List.concat_map (fun (s, q) -> List.map (fun c -> (c, q)) (List.of_seq (String.to_seq s))) pieces in
  let rec go = function
    | [] -> []
    | ('*', false) :: l -> Star :: go l
    | ('?', false) :: l -> Any :: go l
    | ('[', false) :: l ->
      let neg, r = match l with (('!' | '^'), false) :: r -> (true, r) | _ -> (false, l) in
      let rec items acc first = function
        | (']', _) :: r when not first -> Some (List.rev acc, r)
        | (a, _) :: ('-', false) :: (b, _) :: r when b <> ']' -> items ((a, b) :: acc) false r
        | (a, _) :: r -> items ((a, a) :: acc) false r
        | [] -> None in
      (match items [] true r with
       | Some (s, r) -> Set (neg, s) :: go r
       | None -> Is '[' :: go l)
    | (c, _) :: l -> Is c :: go l in
  go chars

let matches p s =
  let n = String.length s in
  let rec go p i = match p with
    | [] -> i = n
    | Star :: r -> go r i || (i < n && go p (i + 1))
    | Any :: r -> i < n && go r (i + 1)
    | Is c :: r -> i < n && s.[i] = c && go r (i + 1)
    | Set (neg, l) :: r ->
      i < n && List.exists (fun (a, b) -> s.[i] >= a && s.[i] <= b) l <> neg && go r (i + 1) in
  go p 0

let magic = List.exists (fun (s, q) -> not q && String.exists (fun c -> c = '*' || c = '?' || c = '[') s)
let plain pieces = String.concat "" (List.map fst pieces)

(* the file names a word matches, in order; none: the word itself *)
let glob pieces =
  (* cut at the slashes: each level's pattern *)
  let levels = List.fold_left (fun acc (s, q) ->
      match String.split_on_char '/' s, acc with
      | first :: more, cur :: done_ ->
        List.fold_left (fun a p -> [ (p, q) ] :: a) (((first, q) :: cur) :: done_) more
      | _ -> acc) [ [] ] pieces |> List.rev_map List.rev in
  let rec walk dirs = function
    | [] -> dirs
    | l :: more ->
      let last = more = [] in
      let next = List.concat_map (fun d ->
          if not (magic l) then begin
            let f = d ^ plain l in
            if last then (if plain l = "" || Sys.file_exists f then [ f ] else [])
            else [ f ^ "/" ]
          end else begin
            let p = pattern l in
            let dot = match p with Is '.' :: _ -> true | _ -> false in
            match Sys.readdir (if d = "" then "." else d) with
            | names ->
              Array.to_list names
              |> List.filter (fun f -> f <> "" && (f.[0] <> '.' || dot) && matches p f)
              |> List.sort compare
              |> List.filter_map (fun f ->
                  if last then Some (d ^ f)
                  else if (try Sys.is_directory (d ^ f) with Sys_error _ -> false) then Some (d ^ f ^ "/")
                  else None)
            | exception Sys_error _ -> []
          end) dirs in
      walk next more in
  match walk [ "" ] levels with [] -> [ plain pieces ] | l -> l

(* ---- $((...)) ---- *)

(* 64 bits everywhere (the i386's own integers have 31) *)
let number s =
  let s = String.trim s in
  if s = "" then Some 0L
  else
    let neg = s.[0] = '-' in
    let d = if neg || s.[0] = '+' then String.sub s 1 (String.length s - 1) else s in
    let n =
      if d = "" || not (is_digit d.[0]) || String.contains d '_' then None
      else if String.length d > 1 && d.[0] = '0' && is_digit d.[1] then Int64.of_string_opt ("0o" ^ d)
      else Int64.of_string_opt d in
    if neg then Option.map Int64.neg n else n

let arithmetic s =
  let n = String.length s and i = ref 0 in
  let bad () = fatal "%s: bad arithmetic" (String.trim s) in
  let rec skip () = if !i < n && String.contains " \t\n\r" s.[!i] then (incr i; skip ()) in
  let is p = skip ();
    let l = String.length p in !i + l <= n && String.sub s !i l = p in
  let take p = i := !i + String.length p in
  let bool b = if b then 1L else 0L in
  let value v = match number (get v) with
    | Some x -> x | None -> fatal "%s: %s is not a number" v (get v) in
  let apply op a b = match op with
    | "*" -> Int64.mul a b | "+" -> Int64.add a b | "-" -> Int64.sub a b
    | "/" | "%" ->
      if b = 0L then fatal "division by zero";
      if op = "/" then Int64.div a b else Int64.rem a b
    | "<<" -> Int64.shift_left a (Int64.to_int b land 63)
    | ">>" -> Int64.shift_right a (Int64.to_int b land 63)
    | "<" -> bool (a < b) | ">" -> bool (a > b) | "<=" -> bool (a <= b) | ">=" -> bool (a >= b)
    | "==" -> bool (a = b) | "!=" -> bool (a <> b)
    | "&" -> Int64.logand a b | "^" -> Int64.logxor a b | "|" -> Int64.logor a b
    | _ -> bad () in
  let levels = [| [ "||" ]; [ "&&" ]; [ "|" ]; [ "^" ]; [ "&" ]; [ "=="; "!=" ];
                  [ "<="; ">="; "<"; ">" ]; [ "<<"; ">>" ]; [ "+"; "-" ]; [ "*"; "/"; "%" ] |] in
  (* [go]: false in the part of && || ?: not taken: nothing assigned, no
     division by zero *)
  let rec assign go =
    skip ();
    let a = !i in
    if !i < n && is_name_start s.[!i] then begin
      while !i < n && is_name_char s.[!i] do incr i done;
      let v = String.sub s a (!i - a) in
      let ops = [ "<<="; ">>="; "*="; "/="; "%="; "+="; "-="; "&="; "^="; "|=" ] in
      match List.find_opt is ops with
      | Some op ->
        take op;
        let r = assign go in
        if go then begin
          let x = apply (String.sub op 0 (String.length op - 1)) (value v) r in
          set v (Int64.to_string x); x
        end else 0L
      | None ->
        if is "=" && not (is "==") then begin
          take "=";
          let x = assign go in
          if go then set v (Int64.to_string x);
          x
        end else (i := a; choice go)
    end else choice go
  and choice go =
    let c = level 0 go in
    if is "?" then begin
      take "?";
      let a = assign (go && c <> 0L) in
      if not (is ":") then bad ();
      take ":";
      let b = assign (go && c = 0L) in
      if c <> 0L then a else b
    end else c
  and level k go =
    if k = Array.length levels then unary go
    else begin
      let l = ref (level (k + 1) go) in
      let rec more () =
        match List.find_opt is levels.(k) with
        | Some op
          when not ((op = "|" && is "||") || (op = "&" && is "&&") || (op = "<" && is "<<")
                    || (op = ">" && is ">>")) ->
          take op;
          (match op with
           | "&&" -> let t = !l <> 0L in let r = level (k + 1) (go && t) in l := bool (t && r <> 0L)
           | "||" -> let t = !l <> 0L in let r = level (k + 1) (go && not t) in l := bool (t || r <> 0L)
           | _ -> let r = level (k + 1) go in l := if go then apply op !l r else 0L);
          more ()
        | _ -> () in
      more (); !l
    end
  and unary go =
    if is "!" then (take "!"; bool (unary go = 0L))
    else if is "-" then (take "-"; Int64.neg (unary go))
    else if is "+" then (take "+"; unary go)
    else if is "~" then (take "~"; Int64.lognot (unary go))
    else if is "(" then begin
      take "(";
      let x = assign go in
      if not (is ")") then bad ();
      take ")"; x
    end else begin
      skip ();
      let a = !i in
      while !i < n && is_name_char s.[!i] do incr i done;
      let t = String.sub s a (!i - a) in
      if t = "" then bad ()
      else if is_name t then (if go then value t else 0L)
      else match number t with Some x -> x | None -> bad ()
    end in
  skip ();
  if !i = n then 0L
  else begin
    let x = assign true in
    skip ();
    if !i < n then bad ();
    x
  end

(* ---- test ---- *)

let test args =
  let int a = match number a with
    | Some n when String.trim a <> "" -> n | _ -> fatal "test: %s: not a number" a in
  let dir f = try Sys.is_directory f with Sys_error _ -> false in
  let size f = try In_channel.with_open_bin f In_channel.length with Sys_error _ -> 0L in
  let unary = [ "-n", (fun a -> a <> ""); "-z", (fun a -> a = "");
                "-e", Sys.file_exists; "-r", Sys.file_exists; "-w", Sys.file_exists;
                "-x", Sys.file_exists; "-d", dir;
                "-f", (fun f -> Sys.file_exists f && not (dir f));
                "-s", (fun f -> dir f || size f > 0L) ] in
  let binary = [ "=", (fun a b -> a = b); "==", (fun a b -> a = b); "!=", (fun a b -> a <> b);
                 "-eq", (fun a b -> int a = int b); "-ne", (fun a b -> int a <> int b);
                 "-lt", (fun a b -> int a < int b); "-le", (fun a b -> int a <= int b);
                 "-gt", (fun a b -> int a > int b); "-ge", (fun a b -> int a >= int b) ] in
  let rec either l =
    let a, r = both l in
    match r with "-o" :: r -> let b, r = either r in (a || b, r) | _ -> (a, r)
  and both l =
    let a, r = one l in
    match r with "-a" :: r -> let b, r = both r in (a && b, r) | _ -> (a, r)
  and one = function
    | a :: op :: b :: r when List.mem_assoc op binary -> ((List.assoc op binary) a b, r)
    | "!" :: (_ :: _ as l) -> let a, r = one l in (not a, r)
    | "(" :: (_ :: _ as l) ->
      (match either l with
       | a, ")" :: r -> (a, r)
       | _ -> fatal "test: ) expected")
    | op :: a :: r when List.mem_assoc op unary -> ((List.assoc op unary) a, r)
    | a :: r -> (a <> "", r)
    | [] -> fatal "test: an argument expected" in
  match args with
  | [] -> false
  | _ -> match either args with
    | r, [] -> r
    | _, x :: _ -> fatal "test: unexpected %s" x

(* ---- printf ---- *)

(* \n and the others; stop: \c *)
let escapes ?(in_b = false) s =
  let b = Buffer.create (String.length s) and n = String.length s in
  let stop = ref false in
  let rec go i =
    if i < n && not !stop then
      if s.[i] <> '\\' || i + 1 >= n then (Buffer.add_char b s.[i]; go (i + 1))
      else begin
        let octal j =
          let k = ref j and v = ref 0 in
          while !k < n && !k < j + 3 && s.[!k] >= '0' && s.[!k] <= '7' do
            v := !v * 8 + Char.code s.[!k] - 48; incr k done;
          Buffer.add_char b (Char.chr (!v land 255)); !k in
        match s.[i + 1] with
        | 'n' -> Buffer.add_char b '\n'; go (i + 2)
        | 't' -> Buffer.add_char b '\t'; go (i + 2)
        | 'r' -> Buffer.add_char b '\r'; go (i + 2)
        | 'a' -> Buffer.add_char b '\007'; go (i + 2)
        | 'b' -> Buffer.add_char b '\b'; go (i + 2)
        | 'f' -> Buffer.add_char b '\012'; go (i + 2)
        | 'v' -> Buffer.add_char b '\011'; go (i + 2)
        | '\\' -> Buffer.add_char b '\\'; go (i + 2)
        | 'c' when in_b -> stop := true
        | '0' when in_b -> go (octal (i + 2))
        | '0' .. '7' -> go (octal (i + 1))
        | c -> Buffer.add_char b '\\'; Buffer.add_char b c; go (i + 2)
      end in
  go 0;
  (Buffer.contents b, !stop)

let printf out fmt args =
  let args = ref args and status = ref 0 and stop = ref false in
  let n = String.length fmt in
  let next () = match !args with a :: l -> args := l; Some a | [] -> None in
  let pad left zero width s =
    let l = String.length s in
    if l >= width then s
    else if left then s ^ String.make (width - l) ' '
    else if zero then
      let sign = if s <> "" && s.[0] = '-' then 1 else 0 in
      String.sub s 0 sign ^ String.make (width - l) '0' ^ String.sub s sign (l - sign)
    else String.make (width - l) ' ' ^ s in
  let once () =
    let i = ref 0 in
    while !i < n && not !stop do
      if fmt.[!i] <> '%' then begin
        let j = Option.value (String.index_from_opt fmt !i '%') ~default:n in
        out (fst (escapes (String.sub fmt !i (j - !i)))); i := j
      end else if !i + 1 < n && fmt.[!i + 1] = '%' then (out "%"; i := !i + 2)
      else begin
        incr i;
        let left = ref false and zero = ref false and plus = ref false in
        while !i < n && String.contains "-0+ #" fmt.[!i] do
          (match fmt.[!i] with '-' -> left := true | '0' -> zero := true | '+' -> plus := true | _ -> ());
          incr i done;
        let digits () =
          if !i < n && fmt.[!i] = '*' then begin
            incr i; Option.bind (next ()) int_of_string_opt
          end else begin
            let a = !i in
            while !i < n && is_digit fmt.[!i] do incr i done;
            int_of_string_opt (String.sub fmt a (!i - a))
          end in
        let width = Option.value (digits ()) ~default:0 in
        let prec = if !i < n && fmt.[!i] = '.' then (incr i; Some (Option.value (digits ()) ~default:0)) else None in
        if !i >= n then fail "printf: %%: a letter expected";
        let c = fmt.[!i] in
        incr i;
        let cut s = match prec with Some p when p < String.length s -> String.sub s 0 p | _ -> s in
        let show = pad !left (!zero && not !left) width in
        match c with
        | 's' -> out (pad !left false width (cut (Option.value (next ()) ~default:"")))
        | 'b' ->
          let s, st = escapes ~in_b:true (Option.value (next ()) ~default:"") in
          out (pad !left false width (cut s)); stop := st
        | 'c' ->
          let s = Option.value (next ()) ~default:"" in
          out (pad !left false width (if s = "" then "" else String.sub s 0 1))
        | 'd' | 'i' | 'u' | 'x' | 'X' | 'o' ->
          let a = Option.value (next ()) ~default:"0" in
          let v =
            if String.length a > 1 && (a.[0] = '\'' || a.[0] = '"') then Int64.of_int (Char.code a.[1])
            else match number a with
              | Some v -> v
              | None -> status := 1; prerr_endline ("sh: printf: " ^ a ^ ": not a number"); 0L in
          out (show (match c with
              | 'x' -> Printf.sprintf "%Lx" v | 'X' -> Printf.sprintf "%LX" v
              | 'o' -> Printf.sprintf "%Lo" v | 'u' -> Printf.sprintf "%Lu" v
              | _ -> (if !plus && v >= 0L then "+" else "") ^ Int64.to_string v))
        | c -> fail "printf: %%%c: not known" c
      end
    done in
  once ();
  let rec again () =
    if !args <> [] && not !stop then begin
      let before = List.length !args in
      once ();
      if List.length !args < before then again ()
    end in
  again ();
  !status

(* the files made for a << of a program only started (a pipe's): they go
   when it has ended *)
let later : string list option ref = ref None
(* a pipe's commands are started, not waited for: each one's pid goes there.
   Not those of a $(...) among its words *)
let starting : (int -> unit) option ref = ref None

(* the status of the last $(...): that of X=$(...) *)
let substituted = ref None

(* ---- words ---- *)

let special_builtins = [ ":"; "."; "break"; "continue"; "eval"; "exit"; "export"; "readonly"; "return";
                         "set"; "shift"; "source"; "trap"; "unset" ]
let language_builtins =
  special_builtins @ [ "["; "command"; "echo"; "false"; "local"; "printf"; "read"; "test"; "true" ]

(* a word's fields: each a list of pieces, text and whether it is quoted *)
let rec fields io (w : word) =
  let done_ = ref [] and cur = ref [] and some = ref false in
  let add s q = if s <> "" || q then (cur := (s, q) :: !cur; some := true) in
  let cut () = if !some then done_ := List.rev !cur :: !done_; cur := []; some := false in
  (* unquoted: split at IFS. Its blanks count together, its other
     characters each end a field *)
  let split v =
    let ifs = ifs () in
    let blank c = String.contains ifs c && String.contains " \t\n" c in
    let sep c = String.contains ifs c in
    let n = String.length v in
    let rec go i =
      if i < n then
        if sep v.[i] then begin
          let j = ref i and hard = ref false in
          while !j < n && blank v.[!j] do incr j done;
          if !j < n && sep v.[!j] then begin
            hard := true; incr j;
            while !j < n && blank v.[!j] do incr j done
          end;
          if !hard && not !some then (some := true);
          cut (); go !j
        end else begin
          let j = ref i in
          while !j < n && not (sep v.[!j]) do incr j done;
          add (String.sub v i (!j - i)) false; go !j
        end in
    go 0 in
  let value v q = if q then add v true else split v in
  let rec each = function
      | Lit s -> add s true
      | Pat s -> add s false
      | Param (("@" | "*") as n, Plain, q) when n = "@" || not q ->
        (match arguments () with
         | [] -> ()
         | a :: l ->
           value a q;
           List.iter (fun a -> cut (); value a q) l)
      | Param (n, op, q) ->
        (match parameter io n op q with
         | `Value v -> value v q
         | `Word w when q -> value (text io w) true
         | `Word w ->                          (* split too, but for its own quotes *)
           List.iter (function Pat s -> split s | p -> each p) w)
      | Command (p, q) -> value (substitute io p) q
      | Arith (w, q) -> value (Int64.to_string (arithmetic (text io w))) q in
  List.iter each w;
  cut ();
  List.rev !done_

and parameter io n op q =
  ignore q;
  let unset () = not (is_set n) in
  let absent colon = unset () || (colon && get n = "") in
  match op with
  | Plain ->
    if !nounset && unset () && n <> "@" && n <> "*" then fatal "%s: not set" n;
    `Value (get n)
  | Length -> `Value (string_of_int (if n = "@" || n = "*" then Array.length !positional - 1
                                     else String.length (get n)))
  | Default (c, w) -> if absent c then `Word w else `Value (get n)
  | Alternative (c, w) -> if absent c then `Value "" else `Word w
  | Assign (c, w) ->
    if absent c then begin
      if not (is_name n) then fatal "$%s: cannot be set" n;
      set n (text io w)
    end;
    `Value (get n)
  | Error (c, w) ->
    if absent c then fatal "%s: %s" n (match text io w with "" -> "not set" | s -> s);
    `Value (get n)
  | Cut (from_end, longest, w) ->
    let v = get n and p = pattern (pieces io w) in
    let l = String.length v in
    let part k = if from_end then String.sub v (l - k) k else String.sub v 0 k in
    let rec find k = if k < 0 || k > l then None
      else if matches p (part k) then Some k else find (if longest then k - 1 else k + 1) in
    `Value (match find (if longest then l else 0) with
        | None -> v
        | Some k -> if from_end then String.sub v 0 (l - k) else String.sub v k (l - k))

(* a word as one text, neither split nor matched: its pieces *)
and pieces io w =
  List.concat_map (function
      | Lit s -> [ (s, true) ]
      | Pat s -> [ (s, false) ]
      | Param (n, op, q) ->
        (match parameter io n op q with
         | `Value v -> [ (v, q) ]
         | `Word w -> if q then [ (text io w, true) ] else pieces io w)
      | Command (p, q) -> [ (substitute io p, q) ]
      | Arith (w, q) -> [ (Int64.to_string (arithmetic (text io w)), q) ]) w

and text io w = plain (pieces io w)

(* a leading ~ *)
and tilde = function
  | Pat s :: more when s <> "" && s.[0] = '~' && (String.length s = 1 && more = [] || String.length s > 1 && s.[1] = '/') ->
    Lit (get "HOME") :: (if String.length s = 1 then more else Pat (String.sub s 1 (String.length s - 1)) :: more)
  | w -> w

and expand io w =
  List.concat_map (fun f -> if magic f then glob f else [ plain f ]) (fields io (tilde w))

(* $(...): what it writes, without the newlines at its end *)
and substitute io p =
  let f = hooks.temp () in
  let s = !starting and l = !later in
  starting := None; later := None;
  Fun.protect ~finally:(fun () -> starting := s; later := l; try Sys.remove f with Sys_error _ -> ()) (fun () ->
      Out_channel.with_open_bin f ignore;
      let o = { name = f; ch = None; live = false } in
      last_status := subshell { io with out = Path o } p;
      substituted := Some !last_status;
      settle (Path o);
      let s = In_channel.with_open_bin f In_channel.input_all in
      let n = ref (String.length s) in
      while !n > 0 && s.[!n - 1] = '\n' do decr n done;
      String.sub s 0 !n)

and subshell io p =
  isolated (fun () ->
      let run f = match f () with
        | () -> !last_status
        | exception Exit n -> n
        | exception Return n -> n
        | exception (Break _ | Continue _) -> !last_status
        | exception Fatal e -> say_error io e; 2 in
      let n = run (fun () -> exec io p) in
      match !on_exit with
      | None -> n
      | Some t -> on_exit := None; last_status := n; ignore (run (fun () -> exec io (parse t))); n)

(* ---- commands ---- *)

(* (nothing to do succeeds; else $? is the last command's until one ends) *)
and exec io p = if p = [] then last_status := 0 else List.iter (item io) p

and item io it =
  if it.background then begin
    match it.first, it.rest with
    | { negated = false; commands = [ Simple _ as c ]; _ }, [] -> last_status := command ~background:true io c
    | _ ->
      match hooks.job ~background:true it.all io with
      | Some n -> last_status := n
      | None -> last_status := subshell io [ { it with background = false } ]
  end else begin
    let last = it.rest = [] in
    let guarded f = incr conditions; Fun.protect ~finally:(fun () -> decr conditions) f in
    let run ~last p = if last then pipeline io p else guarded (fun () -> pipeline io p) in
    last_status := run ~last it.first;
    (* set -e: a failure counts if it is the last command's of the chain *)
    let counts = ref (last && not it.first.negated) in
    let rec go = function
      | [] -> ()
      | (c, p) :: more ->
        if (c = And) = (!last_status = 0) then begin
          last_status := run ~last:(more = []) p;
          counts := more = [] && not p.negated
        end else counts := false;
        go more in
    go it.rest;
    if !errexit && !counts && !conditions = 0 && !last_status <> 0 then raise (Exit !last_status)
  end

and pipeline io p =
  let n = match p.commands with
    | [ c ] -> command io c
    | cs ->
      match hooks.job ~background:false p.text io, hooks.parallel with
      | Some n, _ -> n
      | None, Some f -> f io p
      | None, None ->
        let count = List.length cs in
        let files = List.init (count - 1) (fun _ -> hooks.temp ()) in
        Fun.protect ~finally:(fun () -> List.iter (fun f -> try Sys.remove f with Sys_error _ -> ()) files)
          (fun () ->
             List.iteri (fun i c ->
                 let from = if i = 0 then io.inp else begin
                     let f = List.nth files (i - 1) in
                     File { path = f; text = lazy (In_channel.with_open_bin f In_channel.input_all); pos = 0 }
                   end in
                 let out = if i = count - 1 then io.out else begin
                     let f = List.nth files i in
                     Out_channel.with_open_bin f ignore; Path { name = f; ch = None; live = false }
                   end in
                 let io = { io with inp = from; out } in
                 last_status := part io c;
                 settle out) cs;
             !last_status) in
  if p.negated then (if n = 0 then 1 else 0) else n

(* one of a pipe's commands, here *)
and part io c =
  isolated (fun () ->
      match command io c with
      | n -> n
      | exception Exit n -> n
      | exception Return n -> n
      | exception Fatal e -> say_error io e; 2)

and condition io p =
  incr conditions;
  Fun.protect ~finally:(fun () -> decr conditions) (fun () -> exec io p; !last_status = 0)

(* a loop's body: false, the loop ends *)
and turn io body =
  hooks.between ();
  match exec io body with
  | () -> true
  | exception Break n -> if n > 1 then raise (Break (n - 1)); false
  | exception Continue n -> if n > 1 then raise (Continue (n - 1)); true

and command ?(background = false) io c =
  match c with
  | Simple (assigns, words, redirs) -> simple ~background io assigns words redirs
  | Redirected (c, r) -> redirected io r (fun io -> command io c)
  | Group p -> exec io p; !last_status
  | Subshell p -> let n = subshell io p in settle_io io; n
  | Function (n, c, t) -> Hashtbl.replace functions n (c, t); 0
  | If (branches, otherwise) ->
    let rec go = function
      | [] -> exec io otherwise; !last_status
      | (c, b) :: more -> if condition io c then (exec io b; !last_status) else go more in
    go branches
  | While (until, c, b) ->
    let n = ref 0 in
    let rec go () =
      let ok = match condition io c with
        | ok -> ok <> until
        | exception Break k -> if k > 1 then raise (Break (k - 1)); last_status := 0; false in
      if ok then begin
        let more = turn io b in
        n := !last_status;
        if more then go () else n := 0
      end in
    go (); !n
  | For (v, words, b) ->
    let l = match words with
      | None -> arguments ()
      | Some ws -> List.concat_map (expand io) ws in
    let rec go = function
      | [] -> !last_status
      | x :: more -> set v x; if turn io b then go more else 0 in
    if l = [] then 0 else go l
  | Case (w, choices) ->
    let v = text io (tilde w) in
    (match List.find_opt (fun (ps, _) -> List.exists (fun p -> matches (pattern (pieces io p)) v) ps) choices with
     | None -> 0
     | Some (_, p) -> exec io p; !last_status)

(* f with the redirections; 1 if one fails *)
and redirected io redirs f =
  let opened = ref [] in
  let file name append =
    if not append then Out_channel.with_open_bin name ignore;
    let o = Path { name; ch = None; live = false } in
    opened := o :: !opened; o in
  let one_name io w = match expand io w with [ s ] -> s | l -> String.concat " " l in
  let here = ref [] in
  let apply io r =
    let output o = match r.fd with
      | 1 -> { io with out = o } | 2 -> { io with err = o }
      | n -> fail "%d>: only 1 and 2" n in
    match r.kind with
    | From w ->
      let path = one_name io w in
      if r.fd <> 0 then fail "%d<: only 0" r.fd;
      if path = "/dev/null" then { io with inp = File { path = hooks.null; text = lazy ""; pos = 0 } }
      else begin
        if not (Sys.file_exists path) then fail "%s: no such file" path;
        { io with inp = File { path; text = lazy (In_channel.with_open_bin path In_channel.input_all); pos = 0 } }
      end
    | Here w ->
      let f = hooks.temp () in
      here := f :: !here;
      let t = text io !w in
      Out_channel.with_open_bin f (fun c -> output_string c t);
      { io with inp = File { path = f; text = lazy t; pos = 0 } }
    | To w ->
      let path = one_name io w in
      if path = "/dev/null" then output (file hooks.null true) else output (file path false)
    | Append w ->
      let path = one_name io w in
      output (file (if path = "/dev/null" then hooks.null else path) true)
    | Same w ->
      match r.fd, text io w with
      | 1, "2" -> settle_io io; { io with out = io.err }
      | 2, "1" -> settle_io io; { io with err = io.out }
      | (1, "1" | 2, "2" | 0, "0") -> io
      | _, t -> fail ">&%s: only 1 and 2" t in
  Fun.protect
    ~finally:(fun () ->
        List.iter (fun o -> try settle o with Sys_error _ -> ()) !opened;
        match !later with
        | Some l -> later := Some (!here @ l)
        | None -> List.iter (fun f -> try Sys.remove f with Sys_error _ -> ()) !here)
    (fun () ->
       match List.fold_left apply io redirs with
       | io -> f io
       | exception (Failure_ e | Sys_error e) -> say_error io e; 1)

and simple ~background io assigns words redirs =
  let args = List.concat_map (expand io) words in
  let values () = List.map (fun (k, w) -> (k, text io (tilde w))) assigns in
  let trace values args =
    if !xtrace then begin
      output_string (channel io.err)
        ("+ " ^ String.concat " " (List.map (fun (k, v) -> k ^ "=" ^ v) values @ args) ^ "\n");
      flush (channel io.err)
    end in
  match args with
  | [] ->
    (* one by one: each sees those before it. The status: a $(...)'s *)
    let run _ =
      substituted := None;
      List.iter (fun (k, w) -> let v = text io (tilde w) in trace [ (k, v) ] []; set k v) assigns;
      Option.value !substituted ~default:0 in
    if redirs = [] then run io else redirected io redirs run
  | name :: rest ->
    let values = values () in
    trace values args;
    (* before a command of the shell's: for its time only *)
    let with_values f =
      if values = [] then f () else begin
        let old = List.map (fun (k, _) -> (k, Hashtbl.find_opt vars k)) values in
        List.iter (fun (k, v) -> set k v) values;
        if List.mem name special_builtins then f ()
        else Fun.protect ~finally:(fun () ->
            List.iter (fun (k, o) -> match o with
                | Some v -> Hashtbl.replace vars k v | None -> Hashtbl.remove vars k) old) f
      end in
    let run io =
      try
        match Hashtbl.find_opt functions name with
        | Some (c, _) -> with_values (fun () -> call io name c rest)
        | None ->
          if List.mem name language_builtins then
            with_values (fun () -> let n = language io name rest in said io.out; n)
          else match hooks.builtin name with
            | Some f when not background -> with_values (fun () -> let n = f rest io in said io.out; n)
            | _ -> settle_io io; hooks.program ~background args values io
      with
      | Failure_ e | Sys_error e -> say_error io e; 1 in
    if redirs = [] then run io else redirected io redirs run

and call io name c args =
  let saved = !positional in
  let mine = ref [] in
  locals := mine :: !locals;
  positional := Array.of_list ((if Array.length saved > 0 then saved.(0) else name) :: args);
  Fun.protect
    ~finally:(fun () ->
        positional := saved;
        locals := List.tl !locals;
        List.iter (fun (k, o) -> match o with
            | Some v -> Hashtbl.replace vars k v | None -> Hashtbl.remove vars k) !mine)
    (fun () -> match command io c with n -> n | exception Return n -> n)

(* the built-ins of the language *)
and language io name args =
  let count what = match args with
    | [] -> 1
    | [ n ] -> (match int_of_string_opt n with Some n when n >= 1 -> n | _ -> fatal "%s: %s: not a number" what n)
    | _ -> fatal "%s: too many arguments" what in
  let status_of what = match args with
    | [] -> !last_status
    | n :: _ -> match int_of_string_opt n with Some n -> n land 255 | None -> fatal "%s: %s: not a number" what n in
  let assignment f a = match String.index_opt a '=' with
    | Some i -> f (String.sub a 0 i) (Some (String.sub a (i + 1) (String.length a - i - 1)))
    | None -> f a None in
  let names f = List.iter (assignment (fun k v ->
      if not (is_name k) then fatal "%s: %s: not a name" name k;
      f k v)) args in
  match name with
  | ":" | "true" -> 0
  | "false" -> 1
  | "echo" ->
    let nl, args = match args with "-n" :: l -> ("", l) | l -> ("\n", l) in
    output_string (channel io.out) (String.concat " " args ^ nl); 0
  | "printf" ->
    (match args with
     | [] -> fail "printf: a format expected"
     | "--" :: f :: l | f :: l -> printf (output_string (channel io.out)) f l)
  | "test" -> (try if test args then 0 else 1 with Fatal e -> say_error io e; 2)
  | "[" ->
    (match List.rev args with
     | "]" :: l -> (try if test (List.rev l) then 0 else 1 with Fatal e -> say_error io e; 2)
     | _ -> say_error io "[: ] expected"; 2)
  | "break" -> raise (Break (count name))
  | "continue" -> raise (Continue (count name))
  | "return" -> raise (Return (status_of name))
  | "exit" -> raise (Exit (status_of name))
  | "eval" -> exec io (parse (String.concat " " args)); !last_status
  | "command" ->
    (match args with
     | [] -> 0
     | "-v" :: l ->
       let known c = Hashtbl.mem functions c || List.mem c language_builtins || hooks.builtin c <> None in
       (match l with
        | [ c ] when known c -> output_string (channel io.out) (c ^ "\n"); 0
        | [ c ] -> (match hooks.builtin "which" with Some f -> f [ c ] io | None -> 1)
        | _ -> 2)
     | c :: l ->
       if List.mem c language_builtins then language io c l
       else match hooks.builtin c with
         | Some f -> f l io
         | None -> settle_io io; hooks.program ~background:false args [] io)
  | "export" | "readonly" ->                 (* every variable goes to the programs *)
    names (fun k v -> Option.iter (set k) v); 0
  | "local" ->
    (match !locals with
     | [] -> fatal "local: only in a function"
     | mine :: _ ->
       names (fun k v ->
           if not (List.mem_assoc k !mine) then mine := (k, Hashtbl.find_opt vars k) :: !mine;
           match v with Some v -> set k v | None -> ()));
    0
  | "unset" ->
    (match args with
     | "-f" :: l -> List.iter (Hashtbl.remove functions) l
     | "-v" :: l | l -> List.iter (Hashtbl.remove vars) l);
    0
  | "shift" ->
    let n = match args with [ "0" ] -> 0 | _ -> count name in
    let l = Array.length !positional in
    if n > l - 1 then fail "shift: %d: only %d arguments" n (max 0 (l - 1));
    positional := Array.append [| !positional.(0) |] (Array.sub !positional (n + 1) (l - n - 1));
    0
  | "set" ->
    let zero = if Array.length !positional > 0 then !positional.(0) else "sh" in
    let rec go = function
      | "--" :: l -> positional := Array.of_list (zero :: l)
      | a :: l when String.length a > 1 && (a.[0] = '-' || a.[0] = '+') ->
        String.iteri (fun i c -> if i > 0 then
                         let on = a.[0] = '-' in
                         match c with
                         | 'e' -> errexit := on | 'u' -> nounset := on | 'x' -> xtrace := on
                         | c -> fatal "set: %c%c: only e, u and x" a.[0] c) a;
        go l
      | [] -> ()
      | l -> positional := Array.of_list (zero :: l) in
    if args = [] then
      Hashtbl.fold (fun k v l -> (k ^ "=" ^ v ^ "\n") :: l) vars [] |> List.sort compare
      |> List.iter (output_string (channel io.out))
    else go args;
    0
  | "trap" ->
    (match args with
     | [] -> Option.iter (fun t -> output_string (channel io.out) ("trap -- '" ^ t ^ "' EXIT\n")) !on_exit
     | [ ("EXIT" | "0") ] | [ "-"; ("EXIT" | "0") ] -> on_exit := None
     | [ t; ("EXIT" | "0") ] -> on_exit := Some t
     | _ -> ());                              (* signals: no program gets one *)
    0
  | "." | "source" ->
    (match args with
     | [] -> fatal "%s: a file expected" name
     | f :: l ->
       let t = In_channel.with_open_bin f In_channel.input_all in
       let saved = !positional in
       if l <> [] then positional := Array.of_list (f :: l);
       Fun.protect ~finally:(fun () -> if l <> [] then positional := saved) (fun () ->
           match exec io (parse t) with () -> !last_status | exception Return n -> n))
  | "read" -> read io args
  | _ -> 127

and read io args =
  let raw, names = match args with "-r" :: l -> (true, l) | l -> (false, l) in
  let names = if names = [] then [ "REPLY" ] else names in
  List.iter (fun n -> if not (is_name n) then fatal "read: %s: not a name" n) names;
  let whole = ref true in                     (* the line had its newline *)
  let line () = match io.inp with
    | Console -> flush stdout; hooks.line ()
    | Stream s ->
      let rec go from = match String.index_from_opt s.rest from '\n' with
        | Some j ->
          let l = String.sub s.rest 0 j in
          s.rest <- String.sub s.rest (j + 1) (String.length s.rest - j - 1); Some l
        | None ->
          let n = String.length s.rest in
          match s.fill () with
          | "" -> if n = 0 then None else (let l = s.rest in s.rest <- ""; whole := false; Some l)
          | t -> s.rest <- s.rest ^ t; go n in
      go 0
    | File r ->
      let t = Lazy.force r.text in
      let n = String.length t in
      if r.pos >= n then None
      else match String.index_from_opt t r.pos '\n' with
        | Some j -> let l = String.sub t r.pos (j - r.pos) in r.pos <- j + 1; Some l
        | None -> let l = String.sub t r.pos (n - r.pos) in r.pos <- n; whole := false; Some l in
  (* characters, and whether a \ kept each *)
  let rec gather acc = match line () with
    | None -> (acc <> [], List.rev acc)
    | Some l ->
      let n = String.length l in
      let rec go i acc =
        if i >= n then (true, List.rev acc)
        else if l.[i] = '\\' && not raw then
          if i + 1 >= n then (if !whole then gather acc else (true, List.rev acc))
          else go (i + 2) ((l.[i + 1], true) :: acc)
        else go (i + 1) ((l.[i], false) :: acc) in
      go 0 acc in
  let got, chars = gather [] in
  let ifs = ifs () in
  let sep (c, kept) = not kept && String.contains ifs c in
  let blank (c, kept) = not kept && String.contains ifs c && String.contains " \t\n" c in
  let rec skip = function c :: l when blank c -> skip l | l -> l in
  let str l = String.of_seq (List.to_seq (List.map fst l)) in
  let rec fill names chars = match names with
    | [] -> ()
    | [ n ] ->
      (* the rest, its blanks at the end taken off; one last separator too,
         if nothing else is left *)
      let r = skip (List.rev chars) in
      let r = match r with
        | c :: l when sep c && not (blank c) && not (List.exists sep l) -> skip l
        | r -> r in
      set n (str (List.rev r))
    | n :: more ->
      let rec word acc = function
        | c :: l when not (sep c) -> word (c :: acc) l
        | l -> (List.rev acc, l) in
      let w, l = word [] chars in
      let l = skip l in
      let l = match l with c :: r when sep c -> skip r | l -> l in
      set n (str w); fill more l in
  fill names (skip chars);
  if got && !whole then 0 else 1

(* ---- a whole text ---- *)

(* run it; its errors said. Exit is the caller's *)
let run t =
  let io = !base in
  match parse t with
  | exception (Syntax e | Incomplete e as x) ->
    say_error io (match x with Incomplete _ -> "the end comes inside " ^ e | _ -> e);
    last_status := 2
  | p ->
    (try exec io p with
     | Fatal e -> say_error io e; last_status := 2
     | Return n -> last_status := n
     | Break _ | Continue _ -> ());
    settle_io io

(* as a script: the shell ends with it. Its status, trap's command run *)
let run_to_end t =
  let part t = match run t with () -> () | exception Exit n -> last_status := n in
  part t;
  match !on_exit with
  | None -> !last_status
  | Some t -> let n = !last_status in on_exit := None; part t; n
