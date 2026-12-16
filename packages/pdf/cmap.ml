(* CMaps (ISO 32000-1, 9.7.5; Adobe's Technical Note 5014): a composite
   font's codes (one to four bytes, by the codespace ranges) to CIDs, and
   ToUnicode's (9.10.3) codes to text. Identity-H and Identity-V are built
   in; other predefined CMaps (CJK's) are not known, their codes taken as
   two-byte CIDs. *)

type t = {
  mutable spaces : (int * string * string) list;     (* bytes, low, high *)
  cids : (int * int, int) Hashtbl.t;                 (* (bytes, code) -> CID, single codes *)
  mutable ranges : (int * int * int * int) list;     (* bytes, low, high, first CID *)
  uni : (int * int, string) Hashtbl.t;               (* (bytes, code) -> UTF-8 *)
  mutable identity : bool;
  mutable vertical : bool;
}

type cmap = t

let create () = { spaces = []; cids = Hashtbl.create 64; ranges = []; uni = Hashtbl.create 64; identity = false; vertical = false }

let identity ~vertical =
  let c = create () in
  c.identity <- true; c.vertical <- vertical; c.spaces <- [ (2, "\000\000", "\255\255") ]; c

let code_of s = let v = ref 0 in String.iter (fun ch -> v := (!v lsl 8) lor Char.code ch) s; !v

(* UTF-16BE (ToUnicode's destinations) as UTF-8 *)
let utf16 s =
  let b = Buffer.create 8 in
  let n = String.length s in
  if n = 1 then Glyphs.utf8 b (Char.code s.[0])
  else begin
    let i = ref 0 in
    while !i + 1 < n do
      let u = (Char.code s.[!i] lsl 8) lor Char.code s.[!i + 1] in
      i := !i + 2;
      if u >= 0xD800 && u < 0xDC00 && !i + 1 < n then begin
        let lo = (Char.code s.[!i] lsl 8) lor Char.code s.[!i + 1] in
        i := !i + 2;
        Glyphs.utf8 b (0x10000 + ((u - 0xD800) lsl 10) + (lo land 0x3FF))
      end else Glyphs.utf8 b u
    done
  end;
  Buffer.contents b

(* a CMap's text; [usecmap] gives the CMap it names *)
let parse ?(usecmap = fun _ -> None) ?into data =
  let c = match into with Some c -> c | None -> create () in
  let l = Pdfobj.lexer data in
  let open Pdfobj in
  let rec next () = match token l with TEof -> None | t -> Some t in
  let str () = match token l with TStr s -> Some s | _ -> None in
  let rec loop prev =
    match next () with
    | None -> ()
    | Some t ->
      (match t with
       | TKw "begincodespacerange" ->
         let rec go () = match token l with
           | TStr lo -> (match str () with Some hi -> c.spaces <- (String.length lo, lo, hi) :: c.spaces; go () | None -> ())
           | _ -> () in
         go ()
       | TKw "begincidrange" ->
         let rec go () = match token l with
           | TStr lo ->
             (match str (), token l with
              | Some hi, TInt cid -> c.ranges <- (String.length lo, code_of lo, code_of hi, cid) :: c.ranges; go ()
              | _ -> ())
           | _ -> () in
         go ()
       | TKw "begincidchar" ->
         let rec go () = match token l with
           | TStr code -> (match token l with TInt cid -> Hashtbl.replace c.cids (String.length code, code_of code) cid; go () | _ -> ())
           | _ -> () in
         go ()
       | TKw "beginbfchar" ->
         let rec go () = match token l with
           | TStr code ->
             (match token l with
              | TStr dst -> Hashtbl.replace c.uni (String.length code, code_of code) (utf16 dst); go ()
              | TName n ->
                let b = Buffer.create 4 in
                List.iter (Glyphs.utf8 b) (Glyphs.unicodes_of_name n);
                Hashtbl.replace c.uni (String.length code, code_of code) (Buffer.contents b); go ()
              | _ -> ())
           | _ -> () in
         go ()
       | TKw "beginbfrange" ->
         let rec go () = match token l with
           | TStr lo ->
             (match str () with
              | Some hi ->
                let n = String.length lo and a = code_of lo and b = code_of hi in
                (match token l with
                 | TStr dst ->
                   (* the destination's last byte counts up *)
                   for k = 0 to min (b - a) 65535 do
                     let d = Bytes.of_string dst in
                     let last = Bytes.length d - 1 in
                     if last >= 0 then begin
                       let v = Char.code (Bytes.get d last) + k in
                       Bytes.set d last (Char.chr (v land 255));
                       if last >= 1 && v > 255 then Bytes.set d (last - 1) (Char.chr ((Char.code (Bytes.get d (last - 1)) + v / 256) land 255))
                     end;
                     Hashtbl.replace c.uni (n, a + k) (utf16 (Bytes.to_string d))
                   done;
                   go ()
                 | TArr ->
                   let rec items k = match token l with
                     | TStr dst -> Hashtbl.replace c.uni (n, a + k) (utf16 dst); items (k + 1)
                     | TEndArr -> ()
                     | TEof -> ()
                     | _ -> items (k + 1) in
                   items 0; go ()
                 | _ -> ())
              | None -> ())
           | _ -> () in
         go ()
       | TKw "usecmap" ->
         (match prev with
          | Some (TName n) ->
            (match usecmap n with
             | Some (u : cmap) ->
               c.spaces <- c.spaces @ u.spaces; c.ranges <- c.ranges @ u.ranges;
               Hashtbl.iter (fun k v -> if not (Hashtbl.mem c.cids k) then Hashtbl.replace c.cids k v) u.cids;
               if u.identity then c.identity <- true
             | None -> ())
          | _ -> ())
       | TName "WMode" -> (match token l with TInt 1 -> c.vertical <- true | _ -> ())
       | _ -> ());
      loop (Some t) in
  loop None;
  c

(* the next code of a string from [i]: its bytes' number and its value *)
let next_code c s i =
  let n = String.length s in
  let fits len =
    i + len <= n &&
    List.exists (fun (l, lo, hi) ->
        l = len &&
        (let ok = ref true in
         for k = 0 to len - 1 do
           let b = s.[i + k] in
           if b < lo.[k] || b > hi.[k] then ok := false
         done; !ok)) c.spaces in
  let len =
    if c.spaces = [] then 2
    else match List.find_opt fits [ 1; 2; 3; 4 ] with
      | Some l -> l
      | None ->
        (* no range matches: the shortest range's length *)
        List.fold_left (fun a (l, _, _) -> min a l) 4 c.spaces in
  let len = max 1 (min len (n - i)) in
  let v = ref 0 in
  for k = 0 to len - 1 do v := (!v lsl 8) lor Char.code s.[i + k] done;
  (len, !v)

let cid c (len, code) =
  if c.identity then code
  else match Hashtbl.find_opt c.cids (len, code) with
    | Some cid -> cid
    | None ->
      match List.find_opt (fun (l, lo, hi, _) -> l = len && code >= lo && code <= hi) c.ranges with
      | Some (_, lo, _, first) -> first + code - lo
      | None -> 0

let unicode c (len, code) = Hashtbl.find_opt c.uni (len, code)
