(* Finding machines and pairing them (doc/decisions/remote-ipc.md, "Names
   of machines", phase 1b): the datagrams ipcd broadcasts and sends, the
   code both machines show, the keys of /etc/ipc/peers. The broadcast
   only finds: a machine is trusted by its key, written in peers by `ipc
   trust` once the user has compared the code on both screens.

   A datagram (UDP, port 7419): the body, then the Ed25519 signature of
   the body by the key it carries (or, from Linux, of what ssh-keygen signs for
   it: [sshsig]), then, for a group, the HMAC-SHA-256 of
   the body with the group's secret ("" without one). The body:
   "mynos-ipc-disc/1", the kind ("here": an announcement; "pair": a
   pairing asked), the machine's name, its SSH port, its public key (32
   bytes), its group's name ("" none).

   Without I/O but for the files (peers' keys, read by sshd too), so that
   the host's tests (tests/nettools) run it. *)

open Ssh_wire

let magic = "mynos-ipc-disc/1"
let port = 7419                        (* UDP: datagrams; TCP: ipcd's links *)

let dir = "/etc/ipc"
let peers_file = Filename.concat dir "peers"
let group_file = Filename.concat dir "group"

type kind = Here | Pair

type datagram = {
  kind : kind;
  name : string;
  ssh_port : int;
  pub : string;                        (* the machine's key: 32 bytes *)
  files : string list;                 (* the file services it exports
                                          (fatfs...): a trusted member's
                                          come at /net/NAME by themselves
                                          (mynos-5igf) *)
}

(* a group: its name and secret, or none *)
type group = (string * string) option

let body ~group d =
  str magic ^ str (match d.kind with Here -> "here" | Pair -> "pair")
  ^ str d.name ^ u32 d.ssh_port ^ str d.pub
  ^ str (match group with Some (g, _) -> g | None -> "")
  ^ str (String.concat " " d.files)

(* what ssh-keygen -Y sign -n NAMESPACE signs, for a message (OpenSSH's
   PROTOCOL.sshsig): its hash, wrapped, so that a signature made for another
   purpose with the same key is worth nothing here. For machines whose key a
   program does not hold (Linux's: doc/decisions/ipc-link.md) *)
let sshsig namespace m =
  String.concat "" [ "SSHSIG"; str namespace; str ""; str "sha512"; str (Sha2.sha512 m) ]

let encode ~group ~seed d =
  let b = body ~group d in
  b ^ str (Curve25519.sign ~seed b)
  ^ str (match group with Some (_, secret) -> Sha2.hmac_sha256 ~key:secret b | None -> "")

let valid_name n =
  n <> "" && String.length n <= 40
  && String.for_all (fun c -> match c with
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' -> true
      | _ -> false) n

(* a datagram heard: Ok if it is well made, signed by the key it
   carries, and of our group (with its secret), or of none if we have
   none; Error why *)
let decode ~group s =
  match
    let r = reader s in
    if get_str r <> magic then Error "not an announcement"
    else
      let kind = match get_str r with
        | "here" -> Some Here | "pair" -> Some Pair | _ -> None in
      let name = get_str r in
      let ssh_port = get_u32 r in
      let pub = get_str r in
      let g = get_str r in
      let files = List.filter (( <> ) "") (String.split_on_char ' ' (get_str r)) in
      let b = String.sub s 0 r.pos in
      let signature = get_str r in
      let mac = get_str r in
      if not (at_end r) then Error "bytes left over"
      else match kind with
        | None -> Error "an unknown kind"
        | Some kind ->
          if String.length pub <> 32 then Error "a bad key"
          else if not (valid_name name) then Error "a bad name"
          else if not (List.for_all valid_name files) then Error "a bad service's name"
          else if not (Curve25519.verify ~pub b signature
                       || Curve25519.verify ~pub (sshsig "mynos-ipc-disc" b) signature) then Error "a bad signature"
          else match group with
            | None -> if g = "" then Ok { kind; name; ssh_port; pub; files } else Error "another group's"
            | Some (gname, secret) ->
              if g <> gname then Error "another group's"
              else if mac <> Sha2.hmac_sha256 ~key:secret b then Error "a bad group code"
              else Ok { kind; name; ssh_port; pub; files }
  with
  | x -> x
  | exception (Bad m) -> Error m
  | exception Invalid_argument _ -> Error "malformed"

(* the code both machines show: six digits made from their two keys, in
   either order *)
let code a b =
  let x, y = if a < b then a, b else b, a in
  let h = Sha2.sha256 (x ^ y) in
  let n = ((Char.code h.[0] lsl 16) lor (Char.code h.[1] lsl 8) lor Char.code h.[2]) mod 1_000_000 in
  Printf.sprintf "%03d %03d" (n / 1000) (n mod 1000)

(* /etc/ipc/peers: lines "NAME ssh-ed25519 KEY [ADDRESS [PORT]]" (a
   trusted machine), or, as phase 1 wrote them, "NAME ADDRESS [SSHPORT
   [USER]]" (the key in known_hosts); "#" a comment *)
type peer = {
  pname : string;
  key : string option;
  host : string option;
  ssh_port : int option;
  user : string option;
}

let words l =
  let l = match String.index_opt l '#' with Some i -> String.sub l 0 i | None -> l in
  String.split_on_char ' ' (String.trim l) |> List.filter (( <> ) "")

let int_opt s = int_of_string_opt s

let peer_of_line l =
  match words l with
  | [] -> None
  | name :: "ssh-ed25519" :: b64 :: rest ->
    (match Ssh_keys.pub_of_line ("ssh-ed25519 " ^ b64) with
     | None -> None
     | Some pub ->
       (match rest with
        | [] -> Some { pname = name; key = Some pub; host = None; ssh_port = None; user = None }
        | [ h ] -> Some { pname = name; key = Some pub; host = Some h; ssh_port = None; user = None }
        | [ h; p ] when int_opt p <> None ->
          Some { pname = name; key = Some pub; host = Some h; ssh_port = int_opt p; user = None }
        | _ -> None))
  | [ name; h ] -> Some { pname = name; key = None; host = Some h; ssh_port = None; user = None }
  | [ name; h; p ] when int_opt p <> None ->
    Some { pname = name; key = None; host = Some h; ssh_port = int_opt p; user = None }
  | [ name; h; p; u ] when int_opt p <> None ->
    Some { pname = name; key = None; host = Some h; ssh_port = int_opt p; user = Some u }
  | _ -> None

let read_lines f =
  match In_channel.with_open_bin f In_channel.input_all with
  | t -> String.split_on_char '\n' t
  | exception Sys_error _ -> []

(* the peers, and the lines not understood *)
let peers () =
  List.fold_right (fun l (ok, bad) ->
      if words l = [] then ok, bad
      else match peer_of_line l with
        | Some p -> p :: ok, bad
        | None -> ok, l :: bad) (read_lines peers_file) ([], [])

(* the keys of the trusted machines: who may log in to sshd as "ipc" *)
let peer_keys () = List.filter_map (fun p -> p.key) (fst (peers ()))

let peer_line p =
  String.concat " "
    (List.filter (( <> ) "")
       [ p.pname;
         (match p.key with Some k -> Ssh_keys.alg ^ " " ^ base64 (Ssh_keys.blob k) | None -> "");
         Option.value p.host ~default:"";
         (match p.ssh_port with Some n -> string_of_int n | None -> "");
         Option.value p.user ~default:"" ])

let group () : group =
  match List.find_map (fun l -> match words l with [] -> None | w -> Some w) (read_lines group_file) with
  | Some [ g; secret ] -> Some (g, secret)
  | _ -> None
