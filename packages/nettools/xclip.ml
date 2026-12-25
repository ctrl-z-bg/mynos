(* xbridge's clipboard (mynos-1vvg.10): the X screen's CLIPBOARD as
   clipboard/1 gives it, for the programs whose windows are there. What
   they copy is X's until another program copies: this is then the
   selection's owner, asked by each that pastes. Nothing is fetched before
   a program here pastes. Texts and PNG pictures; files copied here are
   files here, and their paths, a text, there.

   The connection's thread gives the events ([event]); a program's request
   waits in its own. Large ones go by parts (ICCCM's INCR), both ways. *)

module X = Xclient
module C = Clipboard

let max_text = 1 lsl 20 and max_picture = 4 lsl 20

let m = Mutex.create ()
let locked f = Mutex.lock m; Fun.protect ~finally:(fun () -> Mutex.unlock m) f

(* {1 What was copied here} *)

let own : C.item option ref = ref None
let owned () = locked (fun () -> !own <> None)

(* parts to come, to who pastes: its window and property; the data, how
   much of it has gone; when *)
type sending = { win : int; prop : int; kind : int; data : string; mutable at : int; mutable last : float }
let sendings : sending list ref = ref []

let lost () = locked (fun () -> own := None)
let disconnected () = locked (fun () -> own := None; sendings := [])

let text = function
  | C.Text s -> s
  | C.Files { paths; _ } -> String.concat "\n" paths
  | C.Picture _ -> ""

let set x item =
  (match item with
   | C.Text s -> if String.length s > max_text then failwith "more than 1 MB"
   | C.Picture s -> if String.length s > max_picture then failwith "a picture of more than 4 MB"
   | C.Files { paths; _ } -> if paths = [] then failwith "no files");
  locked (fun () -> own := Some item);
  X.request x 22 0 (X.b32 x.X.mail ^ X.b32 (X.atom x "CLIPBOARD") ^ X.b32 0)

let forget x =
  if owned () then begin
    lost ();
    X.request x 22 0 (X.b32 0 ^ X.b32 (X.atom x "CLIPBOARD") ^ X.b32 0)
  end

let string_atom = 31 and atom_atom = 4

let latin1 s =
  let b = Buffer.create (String.length s) in
  let rec go i = if i < String.length s then begin
      let d = String.get_utf_8_uchar s i in
      let c = Uchar.to_int (Uchar.utf_decode_uchar d) in
      Buffer.add_char b (if c < 256 then Char.chr c else '?');
      go (i + Uchar.utf_decode_length d)
    end in
  go 0; Buffer.contents b

let of_latin1 s =
  let b = Buffer.create (String.length s) in
  String.iter (fun c -> Buffer.add_utf_8_uchar b (Uchar.of_char c)) s;
  Buffer.contents b

(* a program there pastes: what was copied here, as the kind it asks *)
let asked x e =
  let win = X.u32 e 12 and selection = X.u32 e 16 and target = X.u32 e 20 in
  let prop = match X.u32 e 24 with 0 -> target | p -> p in
  let a = X.atom x in
  let utf8 = [ a "UTF8_STRING"; a "text/plain;charset=utf-8"; a "text/plain"; a "TEXT" ] in
  let data = match locked (fun () -> !own) with
    | None -> None
    | Some item ->
      let picture = match item with C.Picture _ -> true | _ -> false in
      if target = a "TARGETS" then
        Some (atom_atom, 32, String.concat "" (List.map X.b32
                                                 (target :: if picture then [ a "image/png" ] else utf8 @ [ string_atom ])))
      else if picture then
        (match item with C.Picture s when target = a "image/png" -> Some (target, 8, s) | _ -> None)
      else if target = a "TEXT" then Some (a "UTF8_STRING", 8, text item)
      else if List.mem target utf8 then Some (target, 8, text item)
      else if target = string_atom then Some (target, 8, latin1 (text item))
      else None in
  let given = match data with
    | None -> 0
    | Some (kind, format, s) ->
      if String.length s <= x.X.max - 64 then X.property x win prop kind format s
      else begin
        let now = Unix.gettimeofday () in
        locked (fun () ->
            sendings := { win; prop; kind; data = s; at = 0; last = now }
                        :: List.filter (fun t -> now -. t.last < 30. && (t.win, t.prop) <> (win, prop)) !sendings);
        X.request x 2 0 (X.b32 win ^ X.b32 0x800 ^ X.b32 0x400000);
        X.property x win prop (a "INCR") 32 (X.b32 (String.length s))
      end;
      prop in
  X.request x 25 0 (X.b32 win ^ X.b32 0
                    ^ X.b8 31 ^ X.b8 0 ^ X.b16 0 ^ String.sub e 4 4 ^ X.b32 win ^ X.b32 selection
                    ^ X.b32 target ^ X.b32 given ^ X.b32 0 ^ X.b32 0)

(* the part before was taken: the next; an empty one says it was all *)
let next_part x win prop =
  match locked (fun () -> List.find_opt (fun t -> t.win = win && t.prop = prop) !sendings) with
  | None -> ()
  | Some t ->
    let n = min (x.X.max - 64) (String.length t.data - t.at) in
    X.property x win prop t.kind 8 (String.sub t.data t.at n);
    t.at <- t.at + n; t.last <- Unix.gettimeofday ();
    if n = 0 then locked (fun () -> sendings := List.filter (fun o -> o != t) !sendings)

(* {1 What was copied there} *)

type mail =
  | Converted of int                    (* the property; 0: refused *)
  | Changed                             (* it has a new value *)
  | Value of (int * string) option      (* its type, its bytes *)

(* to the one that fetches (one at a time) *)
let mails : mail Queue.t = Queue.create ()
let rd, wr = Unix.pipe ~cloexec:true ()
let fetching = Mutex.create ()

let post e = locked (fun () -> Queue.push e mails; ignore (Unix.write_substring wr "." 0 1))

let rec wait until =
  match locked (fun () -> if Queue.is_empty mails then None
                 else begin ignore (Unix.read rd (Bytes.create 1) 0 1); Some (Queue.pop mails) end) with
  | Some e -> e
  | None ->
    let left = until -. Unix.gettimeofday () in
    if left <= 0. then failwith "the program that copied does not answer";
    (try ignore (Unix.select [ rd ] [] [] left) with Unix.Unix_error (Unix.EINTR, _, _) -> ());
    wait until

(* the property's value, taken away *)
let value x =
  X.request x 20 1 (X.b32 x.X.mail ^ X.b32 (X.atom x "MYNOS_SELECTION") ^ X.b32 0 ^ X.b32 0 ^ X.b32 0x1000000)
    ~reply:(fun r -> post (Value (Option.map (fun r ->
        X.u32 r 8, String.sub r 32 (X.u32 r 16 * (X.u8 r 1 / 8))) r)));
  let rec go () = match wait (Unix.gettimeofday () +. 5.) with Value v -> v | _ -> go () in
  go ()

let convert x target =
  locked (fun () ->
      while not (Queue.is_empty mails) do ignore (Queue.pop mails); ignore (Unix.read rd (Bytes.create 1) 0 1) done);
  X.request x 24 0 (X.b32 x.X.mail ^ X.b32 (X.atom x "CLIPBOARD") ^ X.b32 target
                    ^ X.b32 (X.atom x "MYNOS_SELECTION") ^ X.b32 0);
  let until = Unix.gettimeofday () +. 3. in
  let rec notified () = match wait until with Converted p -> p <> 0 | _ -> notified () in
  if not (notified ()) then None
  else match value x with
    | Some (kind, _) when kind = X.atom x "INCR" ->
      let b = Buffer.create 65536 in
      let rec parts () =
        let until = Unix.gettimeofday () +. 5. in
        let rec changed () = match wait until with Changed -> () | _ -> changed () in
        changed ();
        match value x with
        | Some (0, _) -> parts ()                (* (told of the one taken already) *)
        | Some (_, "") -> ()
        | None -> failwith "the program that copied has gone"
        | Some (_, s) ->
          if Buffer.length b + String.length s > max_picture then failwith "more than 4 MB";
          Buffer.add_string b s; parts () in
      parts ();
      Some (Buffer.contents b)
    | Some (0, _) | None -> None
    | Some (_, s) -> Some s

let fetch x =
  Mutex.lock fetching;
  Fun.protect ~finally:(fun () -> Mutex.unlock fetching) (fun () ->
      let a = X.atom x in
      let as_text ?(f = Fun.id) t =
        Option.map (fun s ->
            let s = f s in
            if String.length s > max_text then failwith "more than 1 MB";
            C.Text s) (convert x t) in
      match convert x (a "TARGETS") with
      (* (not the kinds: an old program, that has a text) *)
      | None -> (match as_text (a "UTF8_STRING") with
          | None -> as_text ~f:of_latin1 string_atom
          | t -> t)
      | Some s ->
        let kinds = List.init (String.length s / 4) (fun i -> X.u32 s (4 * i)) in
        if List.mem (a "UTF8_STRING") kinds then as_text (a "UTF8_STRING")
        else if List.mem (a "text/plain;charset=utf-8") kinds then as_text (a "text/plain;charset=utf-8")
        else if List.mem string_atom kinds then as_text ~f:of_latin1 string_atom
        else if List.mem (a "image/png") kinds then Option.map (fun s -> C.Picture s) (convert x (a "image/png"))
        else None)

let get x = match locked (fun () -> !own) with Some i -> Some i | None -> fetch x

(* {1 The two sides} *)

(* an event of the X server's that is the clipboard's *)
let event x e =
  match X.u8 e 0 land 127 with
  | 28 ->
    let win = X.u32 e 4 and prop = X.u32 e 8 and deleted = X.u8 e 16 = 1 in
    if win = x.X.mail then begin
      if prop = X.atom x "MYNOS_SELECTION" && not deleted then post Changed
    end else if deleted then next_part x win prop
  | 29 -> if X.u32 e 12 = X.atom x "CLIPBOARD" then lost ()
  | 30 -> asked x e
  | 31 -> post (Converted (X.u32 e 20))
  | _ -> ()

let summary i =
  let kind, summary, size = match i with
    | C.Picture s -> "picture", "", String.length s
    | C.Files { paths; _ } -> "files", String.concat ", " (List.map Filename.basename paths), String.length (text i)
    | C.Text s -> "text", String.map (function '\n' | '\t' -> ' ' | c -> c) (String.sub s 0 (min 60 (String.length s))),
                  String.length s in
  { C.id = 1; kind; summary; size }

(* [x]: the connection, made if need be. No history: the last only *)
let handle : type a. (unit -> X.t) -> a C.request -> a = fun x -> function
  | C.Get -> (match get (x ()) with Some i -> text i | None -> "")
  | C.Set "" -> ()
  | C.Set s -> set (x ()) (C.Text s)
  | C.Get_item -> get (x ())
  | C.Set_item i -> set (x ()) i
  | C.History -> (match locked (fun () -> !own) with Some i -> [ summary i ] | None -> [])
  | C.Choose 1 when owned () -> ()
  | C.Choose _ -> failwith "no such number"
  | C.Forget -> forget (x ())
