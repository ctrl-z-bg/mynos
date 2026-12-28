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

(* Commit and Reveal: a pairing's (below); an ipcd before nettools 1.24 does not
   know them, and hears nothing *)
type kind = Here | Pair | Commit | Reveal

type datagram = {
  kind : kind;
  name : string;
  ssh_port : int;
  pub : string;                        (* the machine's key: 32 bytes *)
  files : string list;                 (* the file services it exports
                                          (fatfs...): a trusted member's
                                          come at /net/NAME by themselves
                                          (mynos-5igf) *)
  hash : string;                       (* Commit: what binds the sender; Reveal: the
                                          other's Commit that it answers *)
  number : string;                     (* Reveal: the number bound; Commit: the other's
                                          Commit that it answers, or "" *)
}

(* a group: its name and secret, or none *)
type group = (string * string) option

let body ~group d =
  str magic ^ str (match d.kind with Here -> "here" | Pair -> "pair" | Commit -> "commit" | Reveal -> "reveal")
  ^ str d.name ^ u32 d.ssh_port ^ str d.pub
  ^ str (match group with Some (g, _) -> g | None -> "")
  ^ str (String.concat " " d.files)
  ^ (match d.kind with Here | Pair -> "" | Commit | Reveal -> str d.hash ^ str d.number)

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
        | "here" -> Some Here | "pair" -> Some Pair | "commit" -> Some Commit | "reveal" -> Some Reveal
        | _ -> None in
      let name = get_str r in
      let ssh_port = get_u32 r in
      let pub = get_str r in
      let g = get_str r in
      let files = List.filter (( <> ) "") (String.split_on_char ' ' (get_str r)) in
      let hash = match kind with Some (Commit | Reveal) -> get_str r | _ -> "" in
      let number = match kind with Some (Commit | Reveal) -> get_str r | _ -> "" in
      let b = String.sub s 0 r.pos in
      let signature = get_str r in
      let mac = get_str r in
      if not (at_end r) then Error "bytes left over"
      else match kind with
        | None -> Error "an unknown kind"
        | Some kind ->
          if String.length pub <> 32 then Error "a bad key"
          else if not (valid_name name) then Error "a bad name"
          else if (match kind with
              | Commit -> String.length hash <> 32 || not (List.mem (String.length number) [ 0; 32 ])
              | Reveal -> String.length hash <> 32 || String.length number <> 32
              | Here | Pair -> false) then Error "a bad pairing"
          else if not (List.for_all valid_name files) then Error "a bad service's name"
          else if not (Curve25519.verify ~pub b signature
                       || Curve25519.verify ~pub (sshsig "mynos-ipc-disc" b) signature) then Error "a bad signature"
          else match group with
            | None -> if g = "" then Ok { kind; name; ssh_port; pub; files; hash; number } else Error "another group's"
            | Some (gname, secret) ->
              if g <> gname then Error "another group's"
              else if mac <> Sha2.hmac_sha256 ~key:secret b then Error "a bad group code"
              else Ok { kind; name; ssh_port; pub; files; hash; number }
  with
  | x -> x
  | exception (Bad m) -> Error m
  | exception Invalid_argument _ -> Error "malformed"

(* ---- pairing (doc/decisions/ipc-link.md, 7; mynos-cog0). Six digits compared by two
   persons stop who stands between the machines only if nobody can choose their part
   after seeing the others': so each side first says a hash that binds it to its key and
   to a number made for this pairing (Commit), and says the number (Reveal) only once it
   has the other's hash, and the other says that it has ours: with its commit each says
   the hash that it answers. So the number is never said to a datagram left over from a
   pairing of before, which answers a hash of before: somebody who says no and begins
   again at once, or a slow machine, is not taken for another. Until nettools 1.23 the code was made from the two keys alone:
   who stands between tried keys until the two codes were the same.

   Without I/O, the time given: the host's tests play the one in the middle *)

let pair_magic = "mynos-ipc-pair/1"
let bound key number = Sha2.sha256 (pair_magic ^ key ^ number)

(* the code: six digits from the two keys, the smaller first, and their numbers *)
let code (key, number) (key', number') =
  let k1, n1, k2, n2 = if key < key' then key, number, key', number' else key', number', key, number in
  let h = Sha2.sha256 (pair_magic ^ k1 ^ k2 ^ n1 ^ n2) in
  let n = ((Char.code h.[0] lsl 16) lor (Char.code h.[1] lsl 8) lor Char.code h.[2]) mod 1_000_000 in
  Printf.sprintf "%03d %03d" (n / 1000) (n mod 1000)

type pairing = {
  who : string;                        (* the other machine's name *)
  key : string;                        (* ours *)
  mine : string;                       (* our number, for this pairing only *)
  mutable theirs : (string * string) option;        (* its key, its hash *)
  mutable their_number : string option;
  mutable where : string * int;        (* its address, its sshd's port *)
  mutable answered : bool;             (* the commit in [theirs] answers ours, of this pairing *)
  mutable revealed : bool;
  mutable past : string list;          (* the hashes that another took the place of: not heard again *)
  mutable news : bool;                 (* something to say at once, without waiting for the two seconds *)
  mutable before : (float * string) option;         (* it asks to pair and binds itself to
                                                       nothing: since when, its key *)
  mutable ended : string option;       (* why *)
  mutable shown : (string * (string * int)) option;      (* the key that the person is asked
                                          about, and where: it, and no other, may be trusted *)
}

let pairing ~who ~key ~number =
  { who; key; mine = number; theirs = None; their_number = None; where = "", 22; answered = false; revealed = false; past = []; news = true;
    before = None; ended = None; shown = None }

(* a datagram heard, from an address *)
let pair_heard p ~now addr d =
  if d.name = p.who && d.pub <> p.key && p.ended = None then
    let ours = bound p.key p.mine in
    match d.kind, p.theirs with
    | Commit, Some (k, h) when k = d.pub && h = d.hash ->
      if d.number = ours && not p.answered then begin p.answered <- true; p.news <- true end
    | Commit, _ when List.mem d.hash p.past -> ()
    | Commit, Some _ when p.revealed ->
      (* our number is out: who binds themselves now has seen it *)
      p.ended <- Some (Printf.sprintf "another pairing began under the name %s, or another machine uses it" p.who)
    | Commit, _ ->
      (match p.theirs with
       | Some (_, h) -> p.past <- h :: List.filteri (fun i _ -> i < 15) p.past | None -> ());
      p.theirs <- Some (d.pub, d.hash); p.their_number <- None; p.where <- addr, d.ssh_port;
      p.answered <- d.number = ours; p.news <- true
    | Reveal, Some (k, h) when k = d.pub && d.hash = ours ->
      if bound k d.number = h then begin
        p.their_number <- Some d.number;
        (* (it answers ours by this too) *)
        if not p.answered then begin p.answered <- true; p.news <- true end
      end
      else p.ended <- Some (Printf.sprintf "the number of %s is not the one it was bound to: somebody may be in the middle" p.who)
    | Pair, None when p.before = None -> p.before <- Some (now, d.pub); p.where <- addr, d.ssh_port
    | _ -> ()

(* what to send now, and again every two seconds, or at once when there is news: kind,
   hash, number (a commit's: the hash it answers, "" with none yet). Our number only to
   who has bound themselves, and to our hash of now *)
let pair_says p =
  p.news <- false;
  if p.ended <> None then []
  else match p.theirs with
    | None -> [ Commit, bound p.key p.mine, "" ]
    | Some (_, h) ->
      (Commit, bound p.key p.mine, h)
      :: (if p.answered then begin p.revealed <- true; [ Reveal, h, p.mine ] end else [])

(* how long who asks to pair may take to bind themselves, before they count as one
   of before, or as somebody who hides that: no six digits then *)
let patience = 8.0

let pair_shown p key = p.shown <- Some (key, p.where)

let pair_state p ~now =
  match p.ended, p.theirs, p.their_number, p.before with
  | Some why, _, _, _ -> `Ended why
  | None, Some (k, _), Some n, _ when p.revealed -> `Code (code (p.key, p.mine) (k, n), k)
  | None, None, _, Some (since, k) when now -. since > patience -> `Before k
  | _ -> `Waiting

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
