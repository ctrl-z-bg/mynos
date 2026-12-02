(* MyNOS BASIC: a line of text as tokens (doc/decisions/basic.md, "Lines,
   numbers and labels"). Keywords and names do not depend on case; a
   keyword inside a name is not a keyword (FORT, TOTAL). *)

type token =
  | Number of string          (* as written: 12, 0.5, 1E3, &HFF *)
  | Text of string            (* without its quotes, "" made one *)
  | Name of string            (* as written, $ included *)
  | Keyword of string         (* in capitals *)
  | Sym of string             (* + - * / \ ^ = <> < > <= >= ( ) [ ] { } , ; : . ? *)
  | Data of string            (* what follows DATA, to the end of the statement *)
  | Comment of string         (* REM or ', and the rest of the line *)

type located = { tok : token; start : int; stop : int }   (* bytes of the line *)

exception Error of string * int   (* the message, where *)

let keywords = [
  "AND"; "OR"; "NOT"; "MOD"; "TRUE"; "FALSE";
  "PRINT"; "INPUT"; "LET"; "IF"; "THEN"; "ELSE"; "ELSEIF"; "ENDIF"; "END"; "FOR"; "TO"; "STEP";
  "NEXT"; "EACH"; "IN"; "WHILE"; "WEND"; "EXIT"; "GOTO"; "GOSUB"; "RETURN"; "ON"; "SUB"; "FUNCTION";
  "GLOBAL"; "DIM"; "APPEND"; "REMOVE"; "DATA"; "READ"; "RESTORE"; "STOP"; "REM"; "DIGITS";
  "RANDOMIZE"; "TRY"; "CATCH"; "RAISE"; "NULL";
  (* the things of 2026 *)
  "LIMIT"; "TRACE"; "CALL"; "SERVICES"; "DESCRIBE"; "REPLAY"; "LISTING"; "EXPLAIN";
  (* the debugger, the tasks (phase 4) *)
  "BREAK"; "SPAWN"; "SEND"; "SHARE"; "HELP";
  (* the machine *)
  "RUN"; "CONT"; "LIST"; "NEW"; "CLEAR"; "EDIT"; "RENUM"; "SAVE"; "LOAD"; "DIR"; "SYSTEM"; "CLS";
  "LOCATE"; "COLOR"; "BORDER"; "PSET"; "PRESET"; "LINE"; "RECT"; "CIRCLE"; "PAINT"; "SOUND";
  "PLAY"; "BEEP"; "WAIT";
  (* the screen (phase 4) *)
  "SCREEN"; "PALETTE"; "SPRITE"; "PUT"; "FRAME";
]

let keyword_table = Hashtbl.create 97
let () = List.iter (fun k -> Hashtbl.replace keyword_table k ()) keywords
let is_keyword s = Hashtbl.mem keyword_table s

let is_letter c = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c = '_'
let is_digit c = c >= '0' && c <= '9'
let is_hex c = is_digit c || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f')

let tokens (s : string) : located list =
  let n = String.length s in
  let out = ref [] in
  let add tok start stop = out := { tok; start; stop } :: !out in
  let i = ref 0 in
  (* the rest of a statement, outside quotes: DATA's items *)
  let rest_of_statement () =
    let st = !i in
    let q = ref false in
    while !i < n && (!q || s.[!i] <> ':') do
      if s.[!i] = '"' then q := not !q;
      incr i
    done;
    String.sub s st (!i - st) in
  while !i < n do
    let c = s.[!i] in
    let st = !i in
    if c = ' ' || c = '\t' || c = '\r' then incr i
    else if c = '\'' then begin
      add (Comment (String.sub s (st + 1) (n - st - 1))) st n;
      i := n
    end
    else if c = '"' then begin
      let b = Buffer.create 16 in
      incr i;
      let closed = ref false in
      while not !closed do
        if !i >= n then raise (Error ("Text without its closing quote", st));
        if s.[!i] = '"' then begin
          if !i + 1 < n && s.[!i + 1] = '"' then (Buffer.add_char b '"'; i := !i + 2)
          else (incr i; closed := true)
        end else (Buffer.add_char b s.[!i]; incr i)
      done;
      add (Text (Buffer.contents b)) st !i
    end
    else if is_digit c || (c = '.' && !i + 1 < n && is_digit s.[!i + 1]) then begin
      while !i < n && is_digit s.[!i] do incr i done;
      if !i < n && s.[!i] = '.' then begin
        incr i;
        while !i < n && is_digit s.[!i] do incr i done
      end;
      (* an exponent: E, a sign, digits *)
      if !i < n && (s.[!i] = 'E' || s.[!i] = 'e') then begin
        let j = ref (!i + 1) in
        if !j < n && (s.[!j] = '+' || s.[!j] = '-') then incr j;
        if !j < n && is_digit s.[!j] then begin
          i := !j;
          while !i < n && is_digit s.[!i] do incr i done
        end
      end;
      add (Number (String.sub s st (!i - st))) st !i
    end
    else if c = '&' && !i + 1 < n && (match s.[!i + 1] with 'H' | 'h' | 'B' | 'b' | 'O' | 'o' -> true | _ -> false) then begin
      i := !i + 2;
      while !i < n && is_hex s.[!i] do incr i done;
      add (Number (String.sub s st (!i - st))) st !i
    end
    else if is_letter c then begin
      while !i < n && (is_letter s.[!i] || is_digit s.[!i]) do incr i done;
      if !i < n && s.[!i] = '$' then incr i;
      let w = String.sub s st (!i - st) in
      let u = String.uppercase_ascii w in
      if u = "REM" then begin
        add (Comment (String.sub s !i (n - !i))) st n;
        i := n
      end else if u = "DATA" then begin
        add (Keyword "DATA") st !i;
        let st2 = !i in
        let r = rest_of_statement () in
        add (Data r) st2 !i
      end else if is_keyword u then add (Keyword u) st !i
      else add (Name w) st !i
    end
    else begin
      let two = if !i + 1 < n then String.sub s !i 2 else "" in
      match two with
      | "<>" | "<=" | ">=" -> add (Sym two) st (!i + 2); i := !i + 2
      | _ ->
        match c with
        | '+' | '-' | '*' | '/' | '\\' | '^' | '=' | '<' | '>' | '(' | ')' | '[' | ']'
        | '{' | '}' | ',' | ';' | ':' | '.' | '?' ->
          add (Sym (String.make 1 c)) st (!i + 1); incr i
        | _ ->
          let j = Value.Utf8.next s !i in
          raise (Error (Printf.sprintf "Unexpected %s" (String.sub s !i (j - !i)), st))
    end
  done;
  List.rev !out

(* A line as LIST writes it: keywords in capitals, the functions' names
   too (when a bracket follows), everything else as typed. *)
let normalize ~is_function s =
  match tokens s with
  | exception Error _ -> s
  | toks ->
    let b = Buffer.create (String.length s) in
    let pos = ref 0 in
    let rec go = function
      | [] -> Buffer.add_string b (String.sub s !pos (String.length s - !pos))
      | t :: rest ->
        let upper =
          match t.tok, rest with
          | Keyword _, _ -> true
          | Name w, { tok = Sym "("; _ } :: _ -> is_function (String.uppercase_ascii w)
          | Name w, _ -> is_function (String.uppercase_ascii w) && (String.uppercase_ascii w = "PI" || String.uppercase_ascii w = "RND")
          | _ -> false in
        if upper then begin
          Buffer.add_string b (String.sub s !pos (t.start - !pos));
          Buffer.add_string b (String.uppercase_ascii (String.sub s t.start (t.stop - t.start)));
          pos := t.stop
        end;
        (match t.tok with
         | Comment _ | Data _ -> ()
         | _ -> ());
        go rest in
    go toks;
    Buffer.contents b
