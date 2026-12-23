(* Locks on a file service's files: see fslock.mli. *)

type owner = Process of int | Opened of int ref

type lock = {
  owner : owner;
  flock : bool;
  exclusive : bool;
  first : float;
  last : float;
}

type t = lock list

let same a b = match a, b with
  | Process p, Process q -> p = q
  | Opened r, Opened s -> r == s
  | _ -> false

let meet a b = a.flock = b.flock && a.first <= b.last && b.first <= a.last

let conflict locks ~alive l =
  List.find_opt (fun k ->
      meet k l && not (same k.owner l.owner) && (k.exclusive || l.exclusive) && alive k.owner) locks

(* what is left of the owner's locks before and after the bytes *)
let clear locks l =
  List.concat_map (fun k ->
      if not (same k.owner l.owner && meet k l) then [ k ]
      else (if k.first < l.first then [ { k with last = l.first -. 1. } ] else [])
           @ (if k.last > l.last then [ { k with first = l.last +. 1. } ] else [])) locks

let set locks ~alive l = l :: clear (List.filter (fun k -> alive k.owner) locks) l

let drop locks owner = List.filter (fun k -> not (same k.owner owner)) locks

let ask locks ~alive ~pid ~opened how (first, last) =
  let on bit = how land bit <> 0 in
  if not (first >= 0. && last >= first) then Fs.fail Fs.invalid;
  let l = { owner = (if on Fs.lk_process then Process pid else Opened opened);
            flock = on Fs.lk_flock; exclusive = on Fs.lk_exclusive; first; last } in
  let nothing = (0, 0, (0., 0.)) in
  if not (on Fs.lk_exclusive || on Fs.lk_shared) then Some (clear locks l), nothing
  else match conflict locks ~alive l with
    | Some k ->
      None, ((match k.owner with Process p -> p | Opened _ -> -1),
             (if k.exclusive then Fs.lk_exclusive else Fs.lk_shared), (k.first, k.last))
    | None -> (if on Fs.lk_test then None else Some (set locks ~alive l)), nothing
