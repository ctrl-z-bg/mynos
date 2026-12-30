(* sata: ahci0's sectors as a program of the system's sees them (mynos-85gq,
   tests/users/ahciwrite.py), run with sudo. Its arguments, one line each,
   "sata: ARG: what came":
     describe                 the description's summary (model, serial)
     write,LBA,COUNT,SEED     COUNT sectors of a pattern (Block.write: over 32,
                              in requests of 32)
     raw33,LBA                one request of 33 sectors, beyond the protocol
     check,LBA,COUNT,SEED     the sectors read back: "same", or where not
     zero,LBA,COUNT           they are all zeros: "same", or where not
     flush                    the disk's cache to its medium
     service=NAME             the disk's service from here on, before the
                              others (ata0: tests/users/atawrite.py)
   The pattern is ahciwrite.py's too: the host compares the image. *)

let service = ref "ahci0"

let pattern lba seed =
  let b = Bytes.make Block.sector '\000' in
  for i = 0 to Block.sector - 1 do
    Bytes.set b i (Char.chr ((lba * 31 + seed * 17 + i * 7) land 255))
  done;
  let h = Printf.sprintf "ahci seed %d sector %d\n" seed lba in
  Bytes.blit_string h 0 b 0 (String.length h);
  Bytes.to_string b

let patterns lba count seed = String.concat "" (List.init count (fun k -> pattern (lba + k) seed))

let compare_at lba want got =
  if want = got then "same"
  else begin
    let k = ref 0 in
    while !k < String.length want && (!k >= String.length got || want.[!k] = got.[!k]) do incr k done;
    Printf.sprintf "differ at sector %d (%d bytes read)" (lba + !k / Block.sector) (String.length got)
  end

let error m = List.hd (String.split_on_char '\n' m)

let run d arg =
  match String.split_on_char ',' arg with
  | [ "describe" ] -> (Ipc.describe !service).Ipc.summary
  | [ "write"; l; c; s ] ->
    let l = int_of_string l and c = int_of_string c and s = int_of_string s in
    Block.write (Lazy.force d) l (patterns l c s); "ok"
  | [ "raw33"; l ] ->
    let l = int_of_string l in
    Block.call (Lazy.force d) (Block.Write (l, patterns l 33 9)); "ok"
  | [ "check"; l; c; s ] ->
    let l = int_of_string l and c = int_of_string c and s = int_of_string s in
    compare_at l (patterns l c s) (Block.read (Lazy.force d) l c)
  | [ "zero"; l; c ] ->
    let l = int_of_string l and c = int_of_string c in
    compare_at l (String.make (c * Block.sector) '\000') (Block.read (Lazy.force d) l c)
  | [ "flush" ] -> Block.call (Lazy.force d) Block.Flush; "ok"
  | _ -> "what?"

let () =
  let d = lazy (Block.connect ~service:!service ()) in
  Array.iteri (fun i arg ->
      if i > 0 && String.starts_with ~prefix:"service=" arg then
        service := String.sub arg 8 (String.length arg - 8)
      else if i > 0 then begin
        let r = match run d arg with
          | r -> r
          | exception Ipc.Remote_error (_, m) -> error m
          | exception Failure m -> error m
          | exception Mynos.Error (_, c) -> "error " ^ Mynos.error_name c
          | exception e -> Printexc.to_string e in
        Printf.printf "sata: %s: %s\n%!" arg r
      end) Sys.argv
