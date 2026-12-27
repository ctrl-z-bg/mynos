(* i386 strand benchmark: allocation, floats, hashing/strings, effects *)
type tree = Leaf | Node of tree * tree
let rec make d = if d = 0 then Node (Leaf, Leaf) else Node (make (d-1), make (d-1))
let rec check = function Leaf -> 0 | Node (l, r) -> 1 + check l + check r
let trees () =
  let n = ref 0 in
  for d = 4 to 18 do
    for _ = 1 to 1 lsl (18 - d) do n := !n + check (make d) done
  done; !n

let nbody steps =
  let n = 5 in
  let x = Array.init n float_of_int and y = Array.init n (fun i -> float_of_int (i*i))
  and z = Array.make n 0.5 and vx = Array.make n 0.01 and vy = Array.make n 0.0
  and vz = Array.make n 0.0 and m = Array.init n (fun i -> 1.0 +. float_of_int i) in
  for _ = 1 to steps do
    for i = 0 to n - 1 do
      for j = i + 1 to n - 1 do
        let dx = x.(i) -. x.(j) and dy = y.(i) -. y.(j) and dz = z.(i) -. z.(j) in
        let d2 = dx *. dx +. dy *. dy +. dz *. dz +. 0.01 in
        let mag = 0.001 /. (d2 *. sqrt d2) in
        vx.(i) <- vx.(i) -. dx *. m.(j) *. mag; vx.(j) <- vx.(j) +. dx *. m.(i) *. mag;
        vy.(i) <- vy.(i) -. dy *. m.(j) *. mag; vy.(j) <- vy.(j) +. dy *. m.(i) *. mag;
        vz.(i) <- vz.(i) -. dz *. m.(j) *. mag; vz.(j) <- vz.(j) +. dz *. m.(i) *. mag
      done
    done;
    for i = 0 to n - 1 do
      x.(i) <- x.(i) +. 0.001 *. vx.(i); y.(i) <- y.(i) +. 0.001 *. vy.(i);
      z.(i) <- z.(i) +. 0.001 *. vz.(i)
    done
  done; x.(0) +. y.(1) +. z.(2)

let hashing () =
  let h = Hashtbl.create 1024 in
  for i = 1 to 300_000 do
    let k = "key" ^ string_of_int (i mod 50_000) in
    Hashtbl.replace h k (i + (try Hashtbl.find h k with Not_found -> 0))
  done;
  Hashtbl.fold (fun _ v a -> a + v land 0xffff) h 0

type _ Effect.t += Tick : int Effect.t
let effects () =
  let open Effect.Deep in
  let n = ref 0 in
  for _ = 1 to 200_000 do
    n := !n + match_with (fun () -> Effect.perform Tick + 1) ()
      { retc = (fun v -> v); exnc = raise;
        effc = (fun (type a) (e : a Effect.t) -> match e with
          | Tick -> Some (fun (k : (a, _) continuation) -> continue k 41)
          | _ -> None) }
  done; !n

let time name f =
  let t = Unix.gettimeofday () in
  let r = f () in
  Printf.printf "%-8s %7.3f s  (%s)\n%!" name (Unix.gettimeofday () -. t) r

let () =
  time "trees" (fun () -> string_of_int (trees ()));
  time "nbody" (fun () -> Printf.sprintf "%.6f" (nbody 400_000));
  time "hashing" (fun () -> string_of_int (hashing ()));
  time "effects" (fun () -> string_of_int (effects ()))
