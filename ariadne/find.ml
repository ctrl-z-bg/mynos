(* find in page (Ariadne's Ctrl-F): the page's text as it is laid out, its
   words and spaces (Layout's frags, in tree order) one after the other;
   a space between two that are apart (another line, another cell); white
   space one space; capitals as small letters (ASCII's, Latin-1's). A
   match: the pieces of the frags it covers (the frag's number, from, to:
   bytes of its shown text), across elements ("foo<b>bar</b>": foobar) *)
let limit = 1000
let fold s =
  let b = Bytes.of_string s in
  let n = Bytes.length b in
  for i = 0 to n - 1 do
    let c = Bytes.get b i in
    if c >= 'A' && c <= 'Z' then Bytes.set b i (Char.lowercase_ascii c)
    else if c = '\xc3' && i + 1 < n then begin
      (* (À to Þ, not ×: to à to þ, the same length) *)
      let d = Char.code (Bytes.get b (i + 1)) in
      if d >= 0x80 && d <= 0x9e && d <> 0x97 then Bytes.set b (i + 1) (Char.chr (d + 0x20))
    end
  done;
  Bytes.to_string b
let space c = c = ' ' || c = '\t' || c = '\n' || c = '\r' || c = '\012'
(* the text to find: folded, its white space runs one space *)
let query q =
  let b = Buffer.create (String.length q) in
  let n = String.length q and i = ref 0 in
  while !i < n do
    let sp = space q.[!i] || (q.[!i] = '\xc2' && !i + 1 < n && q.[!i + 1] = '\xa0') in
    if sp then begin
      if Buffer.length b = 0 || Buffer.nth b (Buffer.length b - 1) <> ' ' then Buffer.add_char b ' ';
      i := !i + (if q.[!i] = '\xc2' then 2 else 1)
    end else (Buffer.add_char b q.[!i]; incr i)
  done;
  fold (Buffer.contents b)
let matches (page : Layout.page) q =
  let q = query q in
  if q = "" || q = " " then [||] else begin
    let b = Buffer.create 4096 in
    (* each byte's frag (-1: a space put between two), from and to in its text *)
    let owner = ref (Array.make 4096 0) and o0 = ref (Array.make 4096 0) and o1 = ref (Array.make 4096 0) in
    let push c fi a z =
      let n = Buffer.length b in
      if n >= Array.length !owner then begin
        let grow x = let y = Array.make (2 * n) 0 in Array.blit x 0 y 0 n; y in
        owner := grow !owner; o0 := grow !o0; o1 := grow !o1
      end;
      Buffer.add_char b c; (!owner).(n) <- fi; (!o0).(n) <- a; (!o1).(n) <- z in
    let spaced () = let n = Buffer.length b in n = 0 || Buffer.nth b (n - 1) = ' ' in
    let prev = ref None in
    Array.iteri (fun i (h : Layout.hit) -> match h.htext with
        | Some t ->
          (match !prev with
           | Some (p : Layout.hit) when not (spaced ()) ->
             (* (another line: it starts left of where the last ended, or
                below or above it; boxes a line apart overlap a pixel) *)
             if h.hx > p.hx + p.hw + 1 || h.hx < p.hx + p.hw - 2 || h.hy >= p.hy + p.hh || h.hy + h.hh <= p.hy then push ' ' (-1) 0 0
           | _ -> ());
          prev := Some h;
          let s = t.tshown in
          let n = String.length s and j = ref 0 in
          while !j < n do
            if space s.[!j] then ((if not (spaced ()) then push ' ' i !j (!j + 1)); incr j)
            else if s.[!j] = '\xc2' && !j + 1 < n && s.[!j + 1] = '\xa0' then ((if not (spaced ()) then push ' ' i !j (!j + 2)); j := !j + 2)
            else (push s.[!j] i !j (!j + 1); incr j)
          done
        | None -> ()) page.Layout.frags;
    let text = fold (Buffer.contents b) in
    let qn = String.length q and tn = String.length text in
    let found = ref [] and count = ref 0 and i = ref 0 in
    while !count < limit && !i + qn <= tn do
      let k = ref 0 in
      while !k < qn && text.[!i + !k] = q.[!k] do incr k done;
      if !k = qn then begin
        (* its pieces: by frag, in order *)
        let parts = ref [] in
        for j = !i to !i + qn - 1 do
          let fi = (!owner).(j) in
          if fi >= 0 then
            parts := (match !parts with
                | (f, a, z) :: rest when f = fi -> (f, min a (!o0).(j), max z (!o1).(j)) :: rest
                | l -> (fi, (!o0).(j), (!o1).(j)) :: l)
        done;
        if !parts <> [] then (found := List.rev !parts :: !found; incr count);
        i := !i + qn
      end else incr i
    done;
    Array.of_list (List.rev !found)
  end
(* a piece's box on the page (x, y, w, h): its frag's, from its text's
   width before it to that up to its end (the frag's end at its text's) *)
let rect (page : Layout.page) (fi, a, z) =
  if fi >= Array.length page.Layout.frags then None
  else
    let h = page.Layout.frags.(fi) in
    match h.htext with
    | Some t when z <= String.length t.tshown ->
      let w k = Layout.text_width page t.tfont (String.sub t.tshown 0 k) in
      let x0 = h.hx + (if a = 0 then 0 else w a) in
      let x1 = if z >= String.length t.tshown then h.hx + h.hw else h.hx + w z in
      Some (x0, h.hy, max 1 (x1 - x0), h.hh)
    | _ -> None
