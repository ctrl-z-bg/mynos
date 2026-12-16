(* PDF's functions (ISO 32000-1, 7.10): sampled (type 0), exponential
   interpolation (2), stitching (3) and PostScript calculator (4), as
   shadings and the Separation and DeviceN colour spaces use them. *)

open Pdfobj

type t = float array -> float array

let clamp lo hi v = if v < lo then lo else if v > hi then hi else v

let rec load f v depth : t =
  if depth > 8 then (fun x -> x)
  else
    match Pdffile.resolve f v with
    | Array a ->
      (* an array of functions, one output each *)
      let fs = Array.map (fun x -> load f x (depth + 1)) a in
      (fun x -> Array.map (fun g -> let r = g x in if Array.length r > 0 then r.(0) else 0.) fs)
    | Name "Identity" -> (fun x -> x)
    | v ->
      let d = Pdffile.dict f v in
      let domain = Pdffile.nums f (find d "Domain") in
      let range = Pdffile.nums f (find d "Range") in
      let clip_in x = Array.mapi (fun i xi ->
          if 2 * i + 1 < Array.length domain then clamp domain.(2 * i) domain.(2 * i + 1) xi else xi) x in
      let clip_out y = if Array.length range = 0 then y else Array.mapi (fun i yi ->
          if 2 * i + 1 < Array.length range then clamp range.(2 * i) range.(2 * i + 1) yi else yi) y in
      match Pdffile.get_int f d "FunctionType" (-1) with
      | 2 ->
        let c0 = match Pdffile.nums f (find d "C0") with [||] -> [| 0. |] | a -> a in
        let c1 = match Pdffile.nums f (find d "C1") with [||] -> [| 1. |] | a -> a in
        let n = Pdffile.get_num f d "N" 1. in
        (fun x ->
           let x = clip_in x in
           let t = if Array.length x > 0 then x.(0) else 0. in
           let tn = if n = 1. then t else Float.pow (Float.max 0. t) n in
           clip_out (Array.mapi (fun i a -> a +. tn *. ((if i < Array.length c1 then c1.(i) else 1.) -. a)) c0))
      | 3 ->
        let fs = Array.map (fun g -> load f g (depth + 1)) (Pdffile.get_array f d "Functions") in
        let bounds = Pdffile.nums f (find d "Bounds") in
        let encode = Pdffile.nums f (find d "Encode") in
        let d0 = if Array.length domain >= 2 then domain.(0) else 0. and d1 = if Array.length domain >= 2 then domain.(1) else 1. in
        (fun x ->
           let x = clip_in x in
           let t = if Array.length x > 0 then x.(0) else 0. in
           let k = Array.length fs in
           if k = 0 then [| 0. |]
           else begin
             let i = ref 0 in
             while !i < k - 1 && !i < Array.length bounds && t >= bounds.(!i) do incr i done;
             let lo = if !i = 0 then d0 else bounds.(!i - 1) in
             let hi = if !i >= Array.length bounds then d1 else bounds.(!i) in
             let e0 = if 2 * !i < Array.length encode then encode.(2 * !i) else 0. in
             let e1 = if 2 * !i + 1 < Array.length encode then encode.(2 * !i + 1) else 1. in
             let u = if hi = lo then e0 else e0 +. (t -. lo) *. (e1 -. e0) /. (hi -. lo) in
             clip_out (fs.(!i) [| u |])
           end)
      | 0 ->
        (match v with
         | Stream s ->
           let data = Pdffile.decode f s in
           let size = Array.map int_of_float (Pdffile.nums f (find d "Size")) in
           let bps = Pdffile.get_int f d "BitsPerSample" 8 in
           let m = Array.length size in
           let n = Array.length range / 2 in
           let encode = match Pdffile.nums f (find d "Encode") with
             | [||] -> Array.init (2 * m) (fun i -> if i mod 2 = 0 then 0. else float (size.(i / 2) - 1))
             | a -> a in
           let decode = match Pdffile.nums f (find d "Decode") with [||] -> range | a -> a in
           let maxv = float ((1 lsl bps) - 1) in
           let sample idx j =
             (* the sample's bits, from the top of each byte *)
             let bit = (idx * n + j) * bps in
             let v = ref 0 in
             for k = 0 to bps - 1 do
               let b = bit + k in
               let byte = b / 8 in
               let on = byte < String.length data && Char.code data.[byte] land (0x80 lsr (b mod 8)) <> 0 in
               v := (!v lsl 1) lor (if on then 1 else 0)
             done;
             float !v in
           (fun x ->
              let x = clip_in x in
              (* multilinear: the nearest sample in each input but the first, linear in it *)
              let e = Array.init m (fun i ->
                  let xi = if i < Array.length x then x.(i) else 0. in
                  let d0 = domain.(2 * i) and d1 = domain.(2 * i + 1) in
                  let v = if d1 = d0 then encode.(2 * i) else encode.(2 * i) +. (xi -. d0) *. (encode.(2 * i + 1) -. encode.(2 * i)) /. (d1 -. d0) in
                  clamp 0. (float (size.(i) - 1)) v) in
              let index rounding =
                let idx = ref 0 and mult = ref 1 in
                for i = 0 to m - 1 do
                  let k = if i = 0 then rounding e.(0) else int_of_float (Float.round e.(i)) in
                  idx := !idx + min (size.(i) - 1) (max 0 k) * !mult;
                  mult := !mult * size.(i)
                done;
                !idx in
              let lo = index (fun v -> int_of_float (Float.of_int (int_of_float v))) and hi = index (fun v -> int_of_float (Float.ceil v)) in
              let frac = e.(0) -. Float.of_int (int_of_float e.(0)) in
              clip_out (Array.init n (fun j ->
                  let s = sample lo j +. frac *. (sample hi j -. sample lo j) in
                  decode.(2 * j) +. s *. (decode.(2 * j + 1) -. decode.(2 * j)) /. maxv)))
         | _ -> (fun x -> x))
      | 4 ->
        (match v with
         | Stream s ->
           let code = Pdffile.decode f s in
           let prog = match parse ~refs:false (lexer code) with Array a -> a | _ -> [||] in
           (fun x ->
              let st = ref (List.rev (Array.to_list (clip_in x))) in
              let pop () = match !st with v :: r -> st := r; v | [] -> 0. in
              let push v = st := v :: !st in
              let rec run (p : Pdfobj.t array) =
                Array.iteri (fun i op ->
                    match op with
                    | Int k -> push (float k)
                    | Real r -> push r
                    | Bool b -> push (if b then 1. else 0.)
                    | Array _ -> ()   (* a procedure: if/ifelse take them *)
                    | Name n ->
                      let b2 f = let b = pop () in let a = pop () in push (f a b) in
                      let b1 f = push (f (pop ())) in
                      let bool v = if v then 1. else 0. in
                      (match n with
                       | "$add" -> b2 ( +. ) | "$sub" -> b2 ( -. ) | "$mul" -> b2 ( *. )
                       | "$div" -> b2 (fun a b -> if b = 0. then 0. else a /. b)
                       | "$idiv" -> b2 (fun a b -> if b = 0. then 0. else Float.of_int (int_of_float a / int_of_float b))
                       | "$mod" -> b2 (fun a b -> if b = 0. then 0. else Float.of_int (int_of_float a mod int_of_float b))
                       | "$neg" -> b1 Float.neg | "$abs" -> b1 Float.abs
                       | "$ceiling" -> b1 Float.ceil | "$floor" -> b1 Float.floor
                       | "$round" -> b1 Float.round | "$truncate" -> b1 Float.trunc
                       | "$sqrt" -> b1 (fun a -> sqrt (Float.abs a))
                       | "$sin" -> b1 (fun a -> sin (a *. Float.pi /. 180.))
                       | "$cos" -> b1 (fun a -> cos (a *. Float.pi /. 180.))
                       | "$atan" -> b2 (fun a b -> let r = Float.atan2 a b *. 180. /. Float.pi in if r < 0. then r +. 360. else r)
                       | "$exp" -> b2 Float.pow
                       | "$ln" -> b1 (fun a -> if a > 0. then log a else 0.)
                       | "$log" -> b1 (fun a -> if a > 0. then log10 a else 0.)
                       | "$cvi" -> b1 Float.trunc | "$cvr" -> ()
                       | "$eq" -> b2 (fun a b -> bool (a = b)) | "$ne" -> b2 (fun a b -> bool (a <> b))
                       | "$gt" -> b2 (fun a b -> bool (a > b)) | "$ge" -> b2 (fun a b -> bool (a >= b))
                       | "$lt" -> b2 (fun a b -> bool (a < b)) | "$le" -> b2 (fun a b -> bool (a <= b))
                       | "$and" -> b2 (fun a b -> Float.of_int (int_of_float a land int_of_float b))
                       | "$or" -> b2 (fun a b -> Float.of_int (int_of_float a lor int_of_float b))
                       | "$xor" -> b2 (fun a b -> Float.of_int (int_of_float a lxor int_of_float b))
                       | "$not" -> b1 (fun a -> if a = 0. then 1. else if a = 1. then 0. else Float.of_int (lnot (int_of_float a)))
                       | "$bitshift" -> b2 (fun a b -> let a = int_of_float a and b = int_of_float b in Float.of_int (if b >= 0 then a lsl b else a asr (- b)))
                       | "$true" -> push 1. | "$false" -> push 0.
                       | "$pop" -> ignore (pop ())
                       | "$dup" -> let a = pop () in push a; push a
                       | "$exch" -> let b = pop () in let a = pop () in push b; push a
                       | "$copy" ->
                         let k = int_of_float (pop ()) in
                         let top = List.filteri (fun i _ -> i < k) !st in
                         st := top @ !st
                       | "$index" -> let k = int_of_float (pop ()) in push (match List.nth_opt !st k with Some v -> v | None -> 0.)
                       | "$roll" ->
                         let j = int_of_float (pop ()) in
                         let k = int_of_float (pop ()) in
                         if k > 0 && k <= List.length !st then begin
                           let top = Array.of_list (List.filteri (fun i _ -> i < k) !st) in
                           let rest = List.filteri (fun i _ -> i >= k) !st in
                           (* the stack's top is top.(0): rolling by j moves elements toward the top *)
                           let arr = Array.init k (fun i -> top.(k - 1 - i)) in   (* bottom to top *)
                           let rolled = Array.init k (fun i -> arr.(((i - j) mod k + k) mod k)) in
                           st := List.rev (Array.to_list rolled) @ rest
                         end
                       | "$if" ->
                         (match (if i > 0 then p.(i - 1) else Null) with
                          | Array body -> if pop () <> 0. then run body
                          | _ -> ())
                       | "$ifelse" ->
                         (match (if i > 1 then p.(i - 2), p.(i - 1) else Null, Null) with
                          | Array a, Array b -> if pop () <> 0. then run a else run b
                          | _ -> ())
                       | _ -> ())
                    | _ -> ()) p in
              run prog;
              let n = Array.length range / 2 in
              let out = Array.make (max n 1) 0. in
              let k = max n 1 in
              for i = k - 1 downto 0 do out.(i) <- pop () done;
              clip_out out)
         | _ -> (fun x -> x))
      | _ -> (fun x -> x)
