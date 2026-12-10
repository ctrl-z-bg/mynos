(* libdom's first step (mynos-cizl): Ariadne's own tree (ariadne/dom.ml,
   ariadne/nodes.ml) in a program whose main is C and whose scripts run in
   QuickJS on threads of their own, as jsd's pages do (ldombench.c). The
   operations below are dom_api.ml's, called from the scripts in process. *)

(* a domain's nodes by id: each domain (a page's thread) its own trees *)
let nodes_key = Domain.DLS.new_key (fun () -> (Hashtbl.create 4096 : (int, Dom.node) Hashtbl.t))
let node n = Hashtbl.find (Domain.DLS.get nodes_key) n
let id (n : Dom.node) = Hashtbl.replace (Domain.DLS.get nodes_key) n.id n; n.id

(* a body with 1000 elements, each with a class and an id *)
let make_body () =
  let doc = Dom.document () in
  let html = Dom.element "html" and body = Dom.element "body" in
  Dom.append doc html; Dom.append html body;
  for i = 0 to 999 do
    let e = Dom.element ~attrs:[ "class", "item c" ^ string_of_int (i mod 7); "id", "e" ^ string_of_int i ] "div" in
    Dom.append body e; ignore (id e)
  done;
  id body

let body = make_body ()

let first_child n = match (node n).first_child with Some c -> id c | None -> -1
let next n = match (node n).next with Some c -> id c | None -> -1
let get_attr n k = match Nodes.find_attr (node n) k with Some a -> Some a.Dom.value | None -> None
let set_attr n k v = Nodes.set_attribute (node n) k v

(* scripts on domains of their own, each its own runtime lock *)
external script_main : int -> int -> int -> int -> unit = "ldom_script_main"
let spawn which threads n =
  List.iter Domain.join (List.init threads (fun i -> Domain.spawn (fun () -> script_main which n i (make_body ()))))

let () =
  Callback.register "ldom_spawn" spawn;
  ignore (Thread.self ());   (* the threads library: C threads may register *)
  Callback.register "ldom_body" (fun () -> body);
  Callback.register "ldom_first_child" first_child;
  Callback.register "ldom_next" next;
  Callback.register "ldom_get_attr" get_attr;
  Callback.register "ldom_set_attr" set_attr
