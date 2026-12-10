(* wg: WireGuard's interface wg0 (netd, services/net/wg.c; mynos-o6qh),
   as Linux's wg and wg-quick:

     wg genkey            a private key (base64), on standard output
     wg pubkey            the public key of the private key on standard
                          input
     wg up [FILE]         wg0 set up from FILE (wg-quick's format;
                          /disk/wg0.conf when none): the Endpoints'
                          names resolved here, netd checks the rest
     wg down              wg0 taken down
     wg [show]            wg0: its public key and port, each peer's
                          endpoint, allowed IPs, latest handshake,
                          transfer

   The private key is the machine's identity on the network: FILE is
   readable by every program of this MyNOS, as every file is. *)

let die m = prerr_endline ("wg: " ^ m); exit 1

let call r =
  try Net.call (Net.connect ()) r with
  | Ipc.Remote_error (_, "unknown request") ->
    die "this netd has no WireGuard (a MyNOS older than 2026-12-03)"
  | Ipc.Remote_error (_, e) -> die e
  | Mynos.Error _ -> die "no network service (net)"

let key_of_base64 s =
  let s = String.trim s in
  match Ssh_wire.unbase64 s with
  | k when String.length k = 32 && String.length s = 44 -> k
  | _ -> die "not a key (44 characters of base64)"
  | exception _ -> die "not a key (44 characters of base64)"

let genkey () =
  let k = Bytes.of_string (Ssh_wire.random 32) in
  (* clamped, as wg genkey does (RFC 7748) *)
  Bytes.set k 0 (Char.chr (Char.code (Bytes.get k 0) land 248));
  Bytes.set k 31 (Char.chr (Char.code (Bytes.get k 31) land 127 lor 64));
  print_endline (Ssh_wire.base64 (Bytes.to_string k))

let pubkey () =
  let k = key_of_base64 (In_channel.input_all stdin) in
  print_endline (Ssh_wire.base64 (Curve25519.x25519_public k))

let is_address h =
  match String.split_on_char '.' h with
  | [ _; _; _; _ ] as l ->
    List.for_all (fun p -> p <> "" && String.for_all (fun c -> c >= '0' && c <= '9') p) l
  | _ -> false

(* "Endpoint = name:port": the name's address, by DNS (netd resolves
   nothing in a configuration) *)
let resolve_endpoints text =
  String.split_on_char '\n' text
  |> List.map (fun line ->
      match String.index_opt line '=' with
      | Some i when String.lowercase_ascii (String.trim (String.sub line 0 i)) = "endpoint" ->
        let v = String.trim (String.sub line (i + 1) (String.length line - i - 1)) in
        (match String.rindex_opt v ':' with
         | Some j ->
           let host = String.sub v 0 j and port = String.sub v (j + 1) (String.length v - j - 1) in
           if is_address host then line
           else (match call (Net.Resolve host) with
               | a -> Printf.sprintf "Endpoint = %s:%s" a port)
         | None -> line)
      | _ -> line)
  |> String.concat "\n"

let up file =
  let text =
    try In_channel.with_open_bin file In_channel.input_all
    with Sys_error _ -> die ("cannot read " ^ file) in
  call (Net.Wg_up (resolve_endpoints text));
  print_string (call Net.Wg_show)

let show () =
  match call Net.Wg_show with
  | "" -> print_endline "wg0 is down (wg up FILE sets it up)"
  | s -> print_string s

let main = function
  | [] | [ "show" ] -> show ()
  | [ "genkey" ] -> genkey ()
  | [ "pubkey" ] -> pubkey ()
  | [ "up" ] -> up "/disk/wg0.conf"
  | [ "up"; file ] -> up file
  | [ "down" ] -> call Net.Wg_down
  | _ -> prerr_endline "usage: wg [show] | wg up [FILE] | wg down | wg genkey | wg pubkey"; exit 2
