(* jsd's OCaml side (doc/decisions/libdom.md, mynos-cizl): linked into jsd
   (jsd.c, JSD_OCAML) with Ariadne's core, its DOM among it, in the 64-bit
   builds. Each page's runtime runs on a domain of its own: a domain's
   calls into OCaml take its own lock, not one shared by all the pages
   (tests/bench/ldom: 4 pages calling at once, 30-200 us a call on one
   lock, 1-9 on domains). *)

external agent_main : nativeint -> unit = "jsd_agent_main"

(* a page's runtime's thread (the runtime's state, jsd.c's): whether it
   was made (OCaml's domains have a limit: 128) *)
let spawn rs = match Domain.spawn (fun () -> agent_main rs) with _ -> true | exception _ -> false

(* ---- the copies of the trees (doc/decisions/libdom.md): the reads a
   page's scripts make answered here, from a copy of its trees that
   Ariadne keeps up to date (Dom_api's copy functions) ----
   A domain's (a page's runtime's) copies, by session (a page's or a
   frame's realm): the copy, the runtime's generation it was synced at (one
   more at each run's start and after each call that may change a tree:
   jsd.c), off for good after a failure (Ariadne then answers all) *)
type copy = { mutable t : Dom_api.t option; mutable gen : int; mutable off : bool }
let copies_key = Domain.DLS.new_key (fun () -> (Hashtbl.create 4 : (string, copy) Hashtbl.t))
let copy_of sid =
  let h = Domain.DLS.get copies_key in
  match Hashtbl.find_opt h sid with
  | Some c -> c
  | None -> let c = { t = None; gen = -1; off = false } in Hashtbl.replace h sid c; c

(* an insertion or a removal that must be Ariadne's at once: its node's
   subtree holds an element that acts as it goes in or out (a script runs,
   a frame is made or dropped, the sheets change, a media element starts or
   stops); a node the copy lacks, Ariadne's too *)
let at_once = [ "script"; "iframe"; "frame"; "object"; "embed"; "link"; "style"; "video"; "audio" ]
let acts_at_once t op args =
  let acts (n : Dom.node) =
    Dom.find (fun (x : Dom.node) -> match x.kind with
        | Dom.Element { name; _ } -> List.mem (String.lowercase_ascii name) at_once
        | _ -> false) n <> None in
  match op, args with
  (* (a template: its contents and their owner document made with it, the
     latter once a document, Ariadne's to make; the copy may not know of it) *)
  | "create", [ _; name ] -> String.lowercase_ascii name = "template"
  | "insert", _ :: c :: _ | "removeChild", [ _; c ] | "remove", [ c ] ->
    (match Dom_api.node t c with n -> acts n | exception _ -> true)
  | _ -> false

(* a call (op :: sid :: its arguments): (0, the answer), (1, []): a sync
   first, (2, []): Ariadne's to answer *)
let read gen = function
  | op :: sid :: args when Dom_api.copy_answers op args ->
    let c = copy_of sid in
    (match c.t with
     | _ when c.off -> (2, [])
     | Some t when c.gen = gen -> (match Dom_api.copy_read t op args with r -> (0, r) | exception _ -> (2, []))
     | _ -> (1, []))
  (* a write kept back (jsd.c's batch): made on the copy now, its answer
     (or its error: (3, [the message]), as Ariadne's would be thrown); a
     node the copy lacks: Ariadne's, now *)
  | (("setAttr" | "removeAttr" | "create" | "createText" | "insert" | "removeChild" | "remove") as op) :: sid :: args ->
    let c = copy_of sid in
    (match c.t with
     | _ when c.off -> (2, [])
     | Some t when c.gen = gen && acts_at_once t op args -> (2, [])
     | Some t when c.gen = gen ->
       (* (a node made: the ids of all the nodes made, in order, first,
          code 4: a template's element, its contents, their document) *)
       (match
          if op = "create" || op = "createText" then
            let r, ids = Dom.recording_ids (fun () -> Dom_api.copy_read t op args) in
            (4, String.concat "," (List.map string_of_int ids) :: r)
          else (0, Dom_api.copy_read t op args)
        with
        | res -> res
        | exception Failure m when not (String.starts_with ~prefix:"no node" m) -> (3, [ m ])
        | exception _ -> (2, []))
     | _ -> (1, []))
  | _ -> (2, [])

(* a sync's answer ("ok" and its entries, or "mismatch": Ariadne's core is
   not this one) into the session's copy: whether it is there now *)
let apply gen sid entries =
  let c = copy_of sid in
  match entries with
  | ok :: l when String.length ok >= 2 && String.sub ok 0 2 = "ok" ->
    (try
       (match c.t with
        | None -> c.t <- Some (Dom_api.copy_start l)
        | Some t -> Dom_api.copy_apply t l);
       c.gen <- gen; true
     with _ -> c.off <- true; c.t <- None; false)
  | _ -> c.off <- true; c.t <- None; false

(* a session gone (its context destroyed): its copy dropped *)
let forget sid = Hashtbl.remove (Domain.DLS.get copies_key) sid

(* the nodes the copies make (create, createText: kept back, sent to
   Ariadne as "made" with their ids) numbered from 2^40, a range Ariadne's
   counter never reaches (Dom.next_id) *)
let () = Atomic.set Dom.next_id (1 lsl 40)
(* (the copy's reads are its own memory's: a node's ends with all its
   children only when they are few, the prelude's walk asking for the next
   ones, a few microseconds each) *)
let () = Dom_api.ends_all_max := 16

let () =
  ignore (Thread.self ());   (* the threads library: jsd's front thread registers *)
  Callback.register "jsd_spawn" spawn;
  Callback.register "jsd_copy_read" read;
  Callback.register "jsd_copy_apply" apply;
  Callback.register "jsd_copy_forget" forget;
  Callback.register "jsd_copy_digest" Core_digest.v
