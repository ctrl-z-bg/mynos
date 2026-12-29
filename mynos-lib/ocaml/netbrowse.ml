(* The machines of the local network that share files (mynos-iydl.6):
   netbrowse.mli. Two ways, as Linux's and macOS's file managers:

   - mDNS / DNS-SD (RFC 6762, 6763): a question for _smb._tcp.local's
     PTR records sent to 224.0.0.251:5353 from a port of our own, which
     makes it a legacy unicast question (RFC 6762 6.7): the answers come
     back to that port, no multicast group joined. The instances' SRV and
     A records come with them as additional records; asked for when not.
   - NetBIOS (RFC 1002): a broadcast name query for "*", then each
     answering machine's node status (unicast): its name, and whether it
     has the file server's name (<20>). For older machines (the D-Link
     DNS-320 announces itself both ways).

   Over netd's UDP; a parser of DNS messages and of NetBIOS's own. *)

type host = {
  name : string;                  (* "synology", "NAS" *)
  address : string;               (* IPv4, dotted *)
  port : int;                     (* SMB's: 445 *)
  via : string list;              (* "mdns", "netbios" *)
}

(* ---- DNS messages ---- *)

let u16 n = let b = Bytes.create 2 in Bytes.set_uint16_be b 0 n; Bytes.to_string b

let encode_name n =
  String.concat "" (List.map (fun l -> String.make 1 (Char.chr (String.length l)) ^ l)
                      (List.filter (( <> ) "") (String.split_on_char '.' n))) ^ "\000"

(* a question for [name], of a type (12 PTR, 33 SRV, 1 A) *)
let question ~id name ty =
  u16 id ^ u16 0 ^ u16 1 ^ u16 0 ^ u16 0 ^ u16 0 ^ encode_name name ^ u16 ty ^ u16 1

exception Bad

(* a name at [o] (compressed or not): it, and where what follows starts *)
let rec read_name s o depth =
  if depth > 16 || o >= String.length s then raise Bad;
  let l = Char.code s.[o] in
  if l = 0 then ([], o + 1)
  else if l land 0xC0 = 0xC0 then begin
    if o + 1 >= String.length s then raise Bad;
    let ptr = ((l land 0x3F) lsl 8) lor Char.code s.[o + 1] in
    let labels, _ = read_name s ptr (depth + 1) in
    (labels, o + 2)
  end else begin
    if o + 1 + l > String.length s then raise Bad;
    let label = String.sub s (o + 1) l in
    let rest, next = read_name s (o + 1 + l) depth in
    (label :: rest, next)
  end

type rr = { rname : string; rtype : int; rdata : string; at : int }   (* at: the rdata's offset *)

let name s o = let l, next = read_name s o 0 in (String.lowercase_ascii (String.concat "." l), next)

(* a message's records: answers, authority, additional *)
let records s =
  if String.length s < 12 then raise Bad;
  let g o = String.get_uint16_be s o in
  let qd = g 4 and an = g 6 and ns = g 8 and ar = g 10 in
  let o = ref 12 in
  for _ = 1 to qd do let _, next = name s !o in o := next + 4 done;
  List.init (an + ns + ar) (fun _ ->
      let rname, next = name s !o in
      if next + 10 > String.length s then raise Bad;
      let rtype = g next and len = g (next + 8) in
      if next + 10 + len > String.length s then raise Bad;
      let r = { rname; rtype; rdata = String.sub s (next + 10) len; at = next + 10 } in
      o := next + 10 + len;
      r)

let dotted d = Printf.sprintf "%d.%d.%d.%d" (Char.code d.[0]) (Char.code d.[1]) (Char.code d.[2]) (Char.code d.[3])

(* the first label of an instance's name, as its machine calls itself:
   "synology._smb._tcp.local" -> "synology" (DNS-SD allows dots and
   spaces in it, escaped by no one here) *)
let instance_label n =
  let suffix = "._smb._tcp.local" in
  if String.ends_with ~suffix n then String.sub n 0 (String.length n - String.length suffix) else n

(* ---- the network ---- *)

let service = "_smb._tcp.local"

let collect n sock ~seconds f =
  let stop = Mynos.uptime () +. seconds in
  let rec go () =
    let left = stop -. Mynos.uptime () in
    if left > 0.01 then begin
      (try Net.call n (Net.Set_timeout (sock, max 10 (int_of_float (left *. 1000.)))) with _ -> ());
      match Net.call n (Net.Recv_from (sock, 9000)) with
      | (addr, port, data) -> (try f addr port data with Bad | Invalid_argument _ -> ()); go ()
      | exception (Ipc.Remote_error _ | Mynos.Error _) -> ()
    end in
  go ()

let mdns ?(seconds = 1.5) n =
  let sock = Net.call n (Net.Udp_bind 0) in
  Fun.protect ~finally:(fun () -> try Net.call n (Net.Close sock) with _ -> ()) (fun () ->
      let send q = ignore (Net.call n (Net.Send_to (sock, "224.0.0.251", 5353, q))) in
      let instances = Hashtbl.create 8 and srv = Hashtbl.create 8 and addrs = Hashtbl.create 8 in
      let take data =
        List.iter (fun r ->
            match r.rtype with
            | 12 when r.rname = service ->
              let target, _ = name data r.at in
              (* its own case kept, for the name shown *)
              let raw, _ = read_name data r.at 0 in
              Hashtbl.replace instances target (match raw with l :: _ -> l | [] -> target)
            | 33 when String.length r.rdata >= 6 ->
              let port = String.get_uint16_be r.rdata 4 in
              let target, _ = name data (r.at + 6) in
              Hashtbl.replace srv r.rname (target, port)
            | 1 when String.length r.rdata = 4 -> Hashtbl.replace addrs r.rname (dotted r.rdata)
            | _ -> ()) (records data) in
      send (question ~id:0x4d59 service 12);
      collect n sock ~seconds (fun _ _ d -> take d);
      (* what the answers left out, asked for: the SRV of an instance, the
         A of a target *)
      let missing_srv = Hashtbl.fold (fun i _ l -> if Hashtbl.mem srv i then l else i :: l) instances [] in
      List.iter (fun i -> send (question ~id:0x4d5a i 33)) missing_srv;
      if missing_srv <> [] then collect n sock ~seconds:0.6 (fun _ _ d -> take d);
      let missing_a = Hashtbl.fold (fun _ (t, _) l -> if Hashtbl.mem addrs t then l else t :: l) srv [] in
      List.iter (fun t -> send (question ~id:0x4d5b t 1)) missing_a;
      if missing_a <> [] then collect n sock ~seconds:0.6 (fun _ _ d -> take d);
      Hashtbl.fold (fun i shown l ->
          match Hashtbl.find_opt srv i with
          | Some (target, port) ->
            (match Hashtbl.find_opt addrs target with
             | Some address -> { name = (if shown = "" then instance_label i else shown); address; port; via = [ "mdns" ] } :: l
             | None -> l)
          | None -> l) instances [])

(* ---- NetBIOS ---- *)

(* a NetBIOS name, first-level encoded (RFC 1001 14.1): 16 bytes, each
   nibble a letter from 'A' *)
let nb_encode n =
  let n = if n = "*" then "*" ^ String.make 15 '\000' else n in
  "\x20" ^ String.concat "" (List.init 16 (fun i ->
      let c = Char.code n.[i] in
      String.init 2 (fun k -> Char.chr (Char.code 'A' + (if k = 0 then c lsr 4 else c land 15))))) ^ "\000"

let nb_query ~id ~broadcast ty =
  u16 id ^ u16 (if broadcast then 0x0110 else 0x0000) ^ u16 1 ^ u16 0 ^ u16 0 ^ u16 0
  ^ nb_encode "*" ^ u16 ty ^ u16 1

(* a node status answer: the machine's names (its own, unique, with the
   file server's suffix 0x20) *)
let node_status data =
  let _, o = read_name data 12 0 in
  let o = o + 10 in
  if o >= String.length data then raise Bad;
  let count = Char.code data.[o] in
  List.init count (fun i ->
      let e = o + 1 + 18 * i in
      if e + 18 > String.length data then raise Bad;
      let nm = String.trim (String.sub data e 15) in
      let suffix = Char.code data.[e + 15] and flags = String.get_uint16_be data (e + 16) in
      (nm, suffix, flags land 0x8000 <> 0))

let netbios ?(seconds = 1.0) n =
  let sock = Net.call n (Net.Udp_bind 0) in
  Fun.protect ~finally:(fun () -> try Net.call n (Net.Close sock) with _ -> ()) (fun () ->
      let who = Hashtbl.create 8 in
      ignore (Net.call n (Net.Send_to (sock, "255.255.255.255", 137, nb_query ~id:0x4d4e ~broadcast:true 0x20)));
      collect n sock ~seconds (fun addr _ _ -> Hashtbl.replace who addr ());
      let found = ref [] in
      Hashtbl.iter (fun addr () ->
          ignore (Net.call n (Net.Send_to (sock, addr, 137, nb_query ~id:0x4d4f ~broadcast:false 0x21)))) who;
      if Hashtbl.length who > 0 then
        collect n sock ~seconds:0.8 (fun addr _ d ->
            let names = node_status d in
            if List.exists (fun (_, s, group) -> s = 0x20 && not group) names then
              match List.find_opt (fun (_, s, group) -> s = 0 && not group) names with
              | Some (nm, _, _) -> found := { name = nm; address = addr; port = 445; via = [ "netbios" ] } :: !found
              | None -> ());
      !found)

(* both at once (NetBIOS in a domain of its own), joined by address:
   mDNS's name kept *)
let smb_hosts ?(seconds = 1.5) () =
  let nb = Domain.spawn (fun () -> try netbios ~seconds:(Float.min seconds 1.0) (Net.connect ()) with _ -> []) in
  let a = try mdns ~seconds (Net.connect ()) with _ -> [] in
  let b = Domain.join nb in
  let merged = List.fold_left (fun acc h ->
      match List.partition (fun x -> x.address = h.address) acc with
      | [ x ], rest -> { x with via = x.via @ h.via } :: rest
      | _ -> h :: acc) a b in
  List.sort (fun x y -> compare (String.lowercase_ascii x.name) (String.lowercase_ascii y.name)) merged
