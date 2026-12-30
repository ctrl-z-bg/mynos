(* A bytecode program's file: its sections, and the debug events in it
   (section DBUG), read without the compiler's libraries. Talo's
   (mynos-mnd8), and the build's, which takes DBUG off the programs whose
   sources Talo has: built with -g, their code is what Talo's own build with
   -g gives, address for address. *)

(* Instruct.debug_event and Location.t of OCaml 5.5: their fields in order *)
type event = {
  pos : int; modname : string; loc : loc; kind : Obj.t; defname : string; info : Obj.t;
  typenv : Obj.t; typsubst : Obj.t; compenv : Obj.t; stacksize : int; repr : Obj.t }
and loc = { first : Lexing.position; last : Lexing.position; ghost : bool }

(* the magic number, where the sections begin, and each (name, offset, length) *)
let sections ic =
  let len = in_channel_length ic in
  seek_in ic (len - 16);
  let n = input_binary_int ic in
  let magic = really_input_string ic 12 in
  if n < 1 || n > 64 || not (String.starts_with ~prefix:"Caml1999X" magic) then failwith "not a bytecode program";
  seek_in ic (len - 16 - 8 * n);
  let t = List.init n (fun _ -> let name = really_input_string ic 4 in let l = input_binary_int ic in name, l) in
  let first = len - 16 - 8 * n - List.fold_left (fun a (_, l) -> a + l) 0 t in
  let p = ref first in
  magic, first, List.map (fun (name, l) -> let o = !p in p := o + l; name, o, l) t

let read ic o l = seek_in ic o; really_input_string ic l

let section file name =
  In_channel.with_open_bin file (fun ic ->
      let _, _, ss = sections ic in
      Option.map (fun (_, o, l) -> read ic o l) (List.find_opt (fun (n, _, _) -> n = name) ss))

(* the program without its debug information *)
let strip a b =
  let ic = open_in_bin a in
  let magic, first, ss = sections ic in
  let ss = List.filter (fun (n, _, _) -> n <> "DBUG") ss in
  let oc = open_out_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ] 0o755 b in
  output_string oc (read ic 0 first);
  List.iter (fun (_, o, l) -> output_string oc (read ic o l)) ss;
  List.iter (fun (n, _, l) -> output_string oc n; output_binary_int oc l) ss;
  output_binary_int oc (List.length ss);
  output_string oc magic;
  close_out oc; close_in ic

(* each event at its address in the code *)
let events file =
  In_channel.with_open_bin file (fun ic ->
      let _, _, ss = sections ic in
      match List.find_opt (fun (n, _, _) -> n = "DBUG") ss with
      | None -> failwith "no debug information"
      | Some (_, o, _) ->
        seek_in ic o;
        let t : (int, event) Hashtbl.t = Hashtbl.create 20000 in
        for _ = 1 to input_binary_int ic do
          let orig = input_binary_int ic in
          let evl : event list = input_value ic in
          let _folders : string list = input_value ic in
          List.iter (fun ev -> Hashtbl.replace t (ev.pos + orig) ev) evl
        done;
        t)
