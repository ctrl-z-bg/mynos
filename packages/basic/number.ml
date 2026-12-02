(* MyNOS BASIC's numbers (number.mli; doc/decisions/basic.md, "Numbers"). *)

type t = Exact of Num.num | Approx of float

exception Error of string

let quota = ref 10_000
let digits = ref 10
(* the domain's own: each task of a program (an OCaml domain) has its own *)
let check_key = Domain.DLS.new_key (fun () -> fun () -> ())
let set_check f = Domain.DLS.set check_key f
let check () = (Domain.DLS.get check_key) ()

let () = Arith_status.set_normalize_ratio true

let error s = raise (Error s)
let too_large () = error "Number too large (use APPROX)"

(* a fraction's record is normalised in place, when it is not yet: a
   task gets its own *)
let copy = function
  | Exact (Num.Ratio r) ->
    let r = Ratio.normalize_ratio r in
    Exact (Num.Ratio (Ratio.create_normalized_ratio (Ratio.numerator_ratio r) (Ratio.denominator_ratio r)))
  | n -> n

let zero = Exact (Num.Int 0)
let one = Exact (Num.Int 1)
let of_int n = Exact (Num.Int n)

(* the parts of an exact number: numerator, denominator (above 0) *)
let parts n =
  match n with
  | Num.Int i -> (Big_int.big_int_of_int i, Big_int.unit_big_int)
  | Num.Big_int b -> (b, Big_int.unit_big_int)
  | Num.Ratio r ->
    let r = Ratio.normalize_ratio r in
    (Ratio.numerator_ratio r, Ratio.denominator_ratio r)

let bits = Big_int.num_bits_big_int

(* the larger of its numerator's and denominator's bits *)
let size n =
  match n with
  | Num.Int _ -> 0
  | Num.Big_int b -> bits b
  | Num.Ratio _ -> let p, q = parts n in max (bits p) (bits q)

let limit () = int_of_float (Float.ceil (float !quota *. 3.321928094887362))

(* an exact result, within the quota *)
let ex n = if size n > limit () then too_large () else Exact n

let of_float f =
  match Float.classify_float f with
  | FP_nan -> error "Out of domain"
  | FP_infinite -> error "Overflow"
  | _ -> Approx f

let checked name f =
  match Float.classify_float f with
  | FP_nan -> error ("Out of domain in " ^ name)
  | FP_infinite -> error ("Overflow in " ^ name)
  | _ -> Approx f

(* the fraction a double is: m * 2^e *)
let exact_of_float f =
  if f = 0. then Num.Int 0
  else begin
    let m, e = Float.frexp f in
    let mi = Int64.of_float (Float.ldexp m 53) in
    let e = e - 53 in
    let mn = Num.num_of_big_int (Big_int.big_int_of_int64 mi) in
    if e >= 0 then Num.mult_num mn (Num.power_num (Num.Int 2) (Num.Int e))
    else Num.div_num mn (Num.power_num (Num.Int 2) (Num.Int (-e)))
  end

let float_of_exact n =
  match n with
  | Num.Int i -> float i
  | Num.Big_int b -> Big_int.float_of_big_int b
  | Num.Ratio _ ->
    let p, q = parts n in
    let bp = bits p and bq = bits q in
    if bp < 1000 && bq < 1000 then Big_int.float_of_big_int p /. Big_int.float_of_big_int q
    else begin
      let sp = max 0 (bp - 64) and sq = max 0 (bq - 64) in
      let p' = Big_int.shift_right_towards_zero_big_int p sp
      and q' = Big_int.shift_right_towards_zero_big_int q sq in
      Float.ldexp (Big_int.float_of_big_int p' /. Big_int.float_of_big_int q') (sp - sq)
    end

let to_float = function Exact n -> float_of_exact n | Approx f -> f
let exact_num = function Exact n -> n | Approx f -> exact_of_float f

let is_zero = function Exact n -> Num.sign_num n = 0 | Approx f -> f = 0.
let is_integer = function Exact n -> Num.is_integer_num n | Approx f -> Float.is_integer f
let is_exact = function Exact _ -> true | Approx _ -> false

(* {1 Arithmetic} *)

let arith nop fop a b =
  match a, b with
  | Exact x, Exact y -> ex (nop x y)
  | _ -> of_float (fop (to_float a) (to_float b))

let add = arith Num.add_num ( +. )
let sub = arith Num.sub_num ( -. )
let mul = arith Num.mult_num ( *. )

let div a b =
  if is_zero b then error "Division by zero";
  arith Num.div_num ( /. ) a b

let neg = function Exact n -> Exact (Num.minus_num n) | Approx f -> Approx (-. f)

let pow a b =
  match a, b with
  | Exact x, Exact y when Num.is_integer_num y ->
    let sx = Num.sign_num x and sy = Num.sign_num y in
    if sx = 0 then begin
      if sy < 0 then error "Division by zero"
      else if sy = 0 then one else zero
    end else if Num.eq_num (Num.abs_num x) (Num.Int 1) then begin
      if sx > 0 || Num.is_integer_num (Num.div_num y (Num.Int 2)) then one else Exact (Num.Int (-1))
    end else begin
      let e = match y with
        | Num.Int i -> abs i
        | _ -> too_large () in
      (* each factor has at least (bits - 1) bits more: a lower bound *)
      if (size x - 1) * e > limit () || (size x <= 1 && e > limit ()) then too_large ();
      check ();
      ex (Num.power_num x y)
    end
  | Approx f, Exact y when Num.is_integer_num y -> checked "^" (Float.pow f (float_of_exact y))
  | _ ->
    let fa = to_float a and fb = to_float b in
    if fa < 0. then error "Out of domain in ^";
    if fa = 0. && fb < 0. then error "Division by zero";
    checked "^" (Float.pow fa fb)

let floor = function
  | Exact n -> Exact (Num.floor_num n)
  | Approx f -> Exact (exact_of_float (Float.floor f))

let fix x =
  match x with
  | Exact n -> if Num.sign_num n < 0 then Exact (Num.minus_num (Num.floor_num (Num.minus_num n))) else floor x
  | Approx f -> Exact (exact_of_float (Float.trunc f))

let int_div a b =
  if is_zero b then error "Division by zero";
  match a, b with
  | Exact x, Exact y -> ex (Num.floor_num (Num.div_num x y))
  | _ -> floor (of_float (to_float a /. to_float b))

let modulo a b =
  if is_zero b then error "Division by zero";
  match a, b with
  | Exact x, Exact y -> ex (Num.sub_num x (Num.mult_num y (Num.floor_num (Num.div_num x y))))
  | _ ->
    let fa = to_float a and fb = to_float b in
    of_float (fa -. fb *. Float.floor (fa /. fb))

let compare a b =
  match a, b with
  | Exact x, Exact y -> Num.compare_num x y
  | Approx x, Approx y -> Stdlib.compare x y
  | _ -> Num.compare_num (exact_num a) (exact_num b)

let equal a b = compare a b = 0

(* {1 Functions} *)

let half = Num.div_num (Num.Int 1) (Num.Int 2)

let round x =
  match x with
  | Exact n ->
    let a = Num.floor_num (Num.add_num (Num.abs_num n) half) in
    Exact (if Num.sign_num n < 0 then Num.minus_num a else a)
  | Approx f -> Exact (exact_of_float (Float.round f))

let round_to x d =
  match x with
  | Exact n ->
    let p = Num.power_num (Num.Int 10) (Num.Int d) in
    (match round (Exact (Num.mult_num n p)) with
     | Exact r -> ex (Num.div_num r p)
     | a -> a)
  | Approx f ->
    let p = Float.pow 10. (float d) in
    of_float (Float.round (f *. p) /. p)

let abs = function Exact n -> Exact (Num.abs_num n) | Approx f -> Approx (Float.abs f)

let sgn x =
  let s = match x with Exact n -> Num.sign_num n | Approx f -> Stdlib.compare f 0. in
  Exact (Num.Int s)

let sqr x =
  match x with
  | Exact n ->
    if Num.sign_num n < 0 then error "Out of domain in SQR";
    let p, q = parts n in
    let sp = Big_int.sqrt_big_int p and sq = Big_int.sqrt_big_int q in
    if Big_int.eq_big_int (Big_int.mult_big_int sp sp) p
    && Big_int.eq_big_int (Big_int.mult_big_int sq sq) q then
      Exact (Num.div_num (Num.num_of_big_int sp) (Num.num_of_big_int sq))
    else checked "SQR" (Float.sqrt (float_of_exact n))
  | Approx f ->
    if f < 0. then error "Out of domain in SQR";
    checked "SQR" (Float.sqrt f)

let func name x =
  (* the points where the answer is exact *)
  let exact_at =
    match name, x with
    | ("SIN" | "TAN" | "ATN"), Exact n when Num.sign_num n = 0 -> Some zero
    | ("COS" | "EXP"), Exact n when Num.sign_num n = 0 -> Some one
    | "LOG", Exact n when Num.eq_num n (Num.Int 1) -> Some zero
    | _ -> None in
  match exact_at with
  | Some r -> r
  | None ->
    let f = to_float x in
    let r = match name with
      | "SIN" -> Float.sin f
      | "COS" -> Float.cos f
      | "TAN" -> Float.tan f
      | "ATN" -> Float.atan f
      | "LOG" -> if f <= 0. then error "Out of domain in LOG" else Float.log f
      | "EXP" -> Float.exp f
      | _ -> invalid_arg "Number.func" in
    checked name r

let pi = Approx (4. *. Float.atan 1.)

let approx x =
  match x with
  | Approx _ -> x
  | Exact n -> checked "APPROX" (float_of_exact n)

let exact x = match x with Exact _ -> x | Approx f -> ex (exact_of_float f)

let close a b tol =
  Num.le_num (Num.abs_num (Num.sub_num (exact_num a) (exact_num b))) (exact_num tol)

let bit op a b =
  let name = "BIT" ^ op in
  let big x =
    match x with
    | Exact n when Num.is_integer_num n && Num.sign_num n >= 0 -> Num.big_int_of_num n
    | _ -> error ("Out of domain in " ^ name) in
  let x = big a and y = big b in
  let r = match op with
    | "AND" -> Big_int.and_big_int x y
    | "OR" -> Big_int.or_big_int x y
    | _ -> Big_int.xor_big_int x y in
  Exact (Num.num_of_big_int r)

(* {1 Conversions} *)

let rec to_string x =
  match x with
  | Approx f ->
    let s = Printf.sprintf "%.15g" f in
    let s = if s = "-0" then "0" else s in
    "~" ^ String.map (fun c -> if c = 'e' then 'E' else c) s
  | Exact n when Num.is_integer_num n -> Num.string_of_num n
  | Exact n ->
    match terminating n with
    | Some k when k <= !digits -> decimals n k
    | _ -> decimals n !digits ^ "…"

(* the decimals of a fraction that ends, if it does: its denominator is
   made of 2s and 5s *)
and terminating n =
  let _, q = parts n in
  let count f q =
    let k = ref 0 and q = ref q in
    let fb = Big_int.big_int_of_int f in
    let continue = ref true in
    while !continue do
      let d, m = Big_int.quomod_big_int !q fb in
      if Big_int.sign_big_int m = 0 then begin incr k; q := d; if !k land 255 = 0 then check () end
      else continue := false
    done;
    (!k, !q) in
  let a, q = count 2 q in
  let b, q = count 5 q in
  if Big_int.eq_big_int q Big_int.unit_big_int then Some (max a b) else None

(* n's first d decimals, cut towards zero *)
and decimals n d =
  let neg = Num.sign_num n < 0 in
  let p, q = parts (Num.abs_num n) in
  let scaled = Big_int.div_big_int (Big_int.mult_big_int p (Big_int.power_int_positive_int 10 d)) q in
  let s = Big_int.string_of_big_int scaled in
  let s = if String.length s <= d then String.make (d + 1 - String.length s) '0' ^ s else s in
  let l = String.length s in
  let body = if d = 0 then s else String.sub s 0 (l - d) ^ "." ^ String.sub s (l - d) d in
  (if neg then "-" else "") ^ body

let frac_string x =
  let n = exact_num x in
  if Num.is_integer_num n then Num.string_of_num n
  else
    let p, q = parts n in
    Big_int.string_of_big_int p ^ "/" ^ Big_int.string_of_big_int q

let decimal_string x =
  match x with
  | Approx f ->
    let try_p p = let s = Printf.sprintf "%.*g" p f in if float_of_string s = f then Some s else None in
    (match try_p 15 with Some s -> Some s | None ->
      match try_p 16 with Some s -> Some s | None -> try_p 17)
  | Exact n when Num.is_integer_num n -> Some (Num.string_of_num n)
  | Exact n ->
    match terminating n with
    | Some k -> Some (decimals n k)
    | None -> None

let to_int what x =
  let n = exact_num x in
  if not (Num.is_integer_num n) then error (what ^ " " ^ to_string x ^ " is not an integer");
  match n with
  | Num.Int i -> i
  | _ -> error (what ^ " " ^ to_string x ^ " is too large")

let to_int_round x =
  let f = Float.round (to_float x) in
  if f > 1e9 then 1_000_000_000 else if f < -1e9 then -1_000_000_000 else int_of_float f

(* {1 Reading} *)

let of_string s =
  let s = String.trim s in
  let n = String.length s in
  let i = ref 0 in
  let peek () = if !i < n then s.[!i] else '\000' in
  let is_digit c = c >= '0' && c <= '9' in
  let int_of_digits base str =
    String.fold_left (fun acc c ->
        let d = match c with
          | '0' .. '9' -> Char.code c - 48
          | 'a' .. 'f' -> Char.code c - 87
          | 'A' .. 'F' -> Char.code c - 55
          | _ -> 99 in
        match acc with
        | Some a when d < base -> Some (Num.add_num (Num.mult_num a (Num.Int base)) (Num.Int d))
        | _ -> None) (Some (Num.Int 0)) str in
  (* a decimal number from !i: digits, a point, digits, an exponent *)
  let decimal () =
    let start = !i in
    while is_digit (peek ()) do incr i done;
    let ip = String.sub s start (!i - start) in
    let fp =
      if peek () = '.' then begin
        incr i;
        let st = !i in
        while is_digit (peek ()) do incr i done;
        String.sub s st (!i - st)
      end else "" in
    if ip = "" && fp = "" then None
    else begin
      let exp =
        if peek () = 'E' || peek () = 'e' then begin
          let save = !i in
          incr i;
          let sign = if peek () = '-' then (incr i; -1) else if peek () = '+' then (incr i; 1) else 1 in
          let st = !i in
          while is_digit (peek ()) do incr i done;
          if !i = st then (i := save; Some 0)
          else match int_of_string_opt (String.sub s st (!i - st)) with
            | Some e -> Some (sign * e)
            | None -> None
        end else Some 0 in
      match exp, int_of_digits 10 (ip ^ fp) with
      | Some e, Some m ->
        let e = e - String.length fp in
        if Num.sign_num m <> 0 && Stdlib.abs e > !quota + String.length ip + String.length fp then too_large ();
        let p = Num.power_num (Num.Int 10) (Num.Int (Stdlib.abs e)) in
        Some (if e >= 0 then Num.mult_num m p else Num.div_num m p)
      | _ -> None
    end in
  let sign = if peek () = '-' then (incr i; true) else if peek () = '+' then (incr i; false) else false in
  let v =
    if peek () = '&' && !i + 1 < n then begin
      let base = match s.[!i + 1] with 'H' | 'h' -> 16 | 'B' | 'b' -> 2 | 'O' | 'o' -> 8 | _ -> 0 in
      if base = 0 || !i + 2 >= n then None
      else begin
        let r = int_of_digits base (String.sub s (!i + 2) (n - !i - 2)) in
        i := n; r
      end
    end else
      match decimal () with
      | None -> None
      | Some p ->
        let rest = String.trim (String.sub s !i (n - !i)) in
        if rest = "" then (i := n; Some p)
        else if rest.[0] = '/' then begin
          (* a fraction, as FRAC$ writes it *)
          let q = String.trim (String.sub rest 1 (String.length rest - 1)) in
          let n' = String.length q in
          if n' > 0 && String.for_all is_digit q then begin
            match int_of_digits 10 q with
            | Some q when Num.sign_num q <> 0 -> i := n; Some (Num.div_num p q)
            | _ -> None
          end else None
        end else None in
  match v with
  | Some v when !i >= n -> Some (ex (if sign then Num.minus_num v else v))
  | _ -> None
