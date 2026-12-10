(* tests/ipc: the remote caller's identity (mynos-3vfk.4,
   doc/decisions/remote-ipc.md, phase 3). Run by tools/run-tests.sh's
   sec_ipc_pair, once two machines trust each other:

     whotest.byte serve          on A: the service "whoami", which answers
                                 who calls it, as Ipc.caller says
     whotest.byte ask MACHINE    on B, after "ipc import MACHINE whoami
                                 approvals clipboard": A's whoami says B,
                                 its key's fingerprint, this pid and
                                 program; A's approvalsd names B as its key
                                 proved it; A's clipboard, exported to
                                 another machine only, refused

   One line per check, "whotest: ok NAME" or "whotest: FAIL NAME: WHY",
   then "whotest: done N failed". *)

type _ request = Who : string request

module Protocol = struct
  let id = "whoami/1"
  let summary = "Who calls, as this service sees it (a test)."
  let requests = Ipc.[ request ~safe:true 0 "who" "The caller: local, or MACHINE KEY PID PROGRAM."
                         Wire.unit Wire.string ]
  type 'a r = 'a request
  type 'a request = 'a r
  type packed = Request : 'a request -> packed
  let write_request (type a) w (r : a request) = match r with Who -> Wire.write w Wire.int 0
  let read_request r =
    match Wire.read r Wire.int with
    | 0 -> Request Who
    | n -> raise (Wire.Error (Printf.sprintf "whoami: unknown request %d" n))
  let reply : type a. a request -> a Wire.t = function Who -> Wire.string
end

module W = Ipc.Make (Protocol)

let failed = ref 0

let check name ok detail =
  if ok then Printf.printf "whotest: ok %s\n%!" name
  else begin
    incr failed;
    Printf.printf "whotest: FAIL %s: %s\n%!" name (detail ())
  end

let message = function
  | Ipc.Remote_error (_, m) -> m
  | Mynos.Error (f, c) -> f ^ ": " ^ Mynos.error_name c
  | e -> Printexc.to_string e

let contains s sub =
  let n = String.length sub in
  let rec go i = i + n <= String.length s && (String.sub s i n = sub || go (i + 1)) in
  go 0

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [ "serve" ] ->
    W.serve "whoami" { W.handle = fun (type a) caller (r : a request) : a ->
        match r with
        | Who ->
          match Ipc.remote caller with
          | Some r -> Printf.sprintf "%s %s %d %s" r.Ipc.machine r.Ipc.key r.Ipc.rpid r.Ipc.program
          | None -> if Ipc.bridged caller then "unverified" else "local" }
  | [ "ask"; m ] ->
    let me = Mynos.getpid () in
    (match W.call (W.connect (m ^ "/whoami")) Who with
     | answer ->
       (match String.split_on_char ' ' answer with
        | [ machine; key; pid; program ] ->
          check "whoami: this machine, its key, this pid and program"
            (machine = "b" && String.length key > 10 && int_of_string_opt pid = Some me
             && program = "whotest")
            (fun () -> answer)
        | _ -> check "whoami: this machine, its key, this pid and program" false (fun () -> answer))
     | exception e -> check "whoami: this machine, its key, this pid and program" false
                        (fun () -> message e));
    (match Approvals.connect ~service:(m ^ "/approvals") () with
     | exception e -> check "approvals: the asker's machine, verified" false (fun () -> message e)
     | ap ->
       match
         let id = Approvals.call ap (Approvals.Post ("whotest", "a test", "an action from b")) in
         let p = List.find_opt (fun (p : Approvals.pending) -> p.id = id)
             (Approvals.call ap Approvals.Pending) in
         Approvals.call ap (Approvals.Withdraw id);
         p
       with
       | Some p -> check "approvals: the asker's machine, verified"
                     (contains p.asker "from b (whotest on it, its key verified)")
                     (fun () -> p.asker)
       | None -> check "approvals: the asker's machine, verified" false (fun () -> "not listed")
       | exception e -> check "approvals: the asker's machine, verified" false (fun () -> message e));
    (* exported to another machine only (exports: "clipboard full c") *)
    (match Ipc.describe ~timeout:10.0 (m ^ "/clipboard") with
     | _ -> check "an export for another machine: refused" false (fun () -> "it answered")
     | exception e ->
       check "an export for another machine: refused"
         (String.starts_with ~prefix:"not_allowed" (message e)
          || contains (message e) "not_allowed")
         (fun () -> message e));
    Printf.printf "whotest: done %d failed\n%!" !failed
  | _ -> prerr_endline "usage: whotest.byte serve | whotest.byte ask MACHINE"; exit 2
