(* Every Z80 instruction through retro's disassembler and back through
   zasm: the text zasm's bytes disassemble to must be the text it was
   given (an opcode with two encodings, as ED 4C for NEG, comes back as the
   usual one: the same text, other bytes). The DB lines (no instruction)
   are skipped. Prints a line per mismatch and a summary. *)

let () =
  let pc = 0x4000 in
  let seqs = ref [] in
  let add l = seqs := l :: !seqs in
  for op = 0 to 255 do
    if not (List.mem op [ 0xCB; 0xDD; 0xED; 0xFD ]) then add [ op ];
    add [ 0xCB; op ]; add [ 0xED; op ];
    if not (List.mem op [ 0xCB; 0xDD; 0xED; 0xFD ]) then (add [ 0xDD; op ]; add [ 0xFD; op ]);
    add [ 0xDD; 0xCB; 0x12; op ]; add [ 0xFD; 0xCB; 0xEE; op ]
  done;
  let ok = ref 0 and same_bytes = ref 0 and skipped = ref 0 and bad = ref 0 in
  List.iter (fun seq ->
      let mem = Array.make 0x10000 0 in
      List.iteri (fun i b -> mem.(pc + i) <- b) seq;
      let n = List.length seq in
      (* operands after the opcode: a displacement or n, then nn *)
      mem.(pc + n) <- 0x12; mem.(pc + n + 1) <- 0x34; mem.(pc + n + 2) <- 0x56;
      let text, len = Z80_disasm.disasm (fun a -> mem.(a)) pc in
      if String.length text >= 2 && String.sub text 0 2 = "DB" then incr skipped
      else
        match Zasm.assemble ~file:"rt" (Printf.sprintf "    org 0x%04X\n    %s\n" pc text) with
        | exception Zasm.Error (_, _, m) ->
          incr bad; Printf.printf "FAIL %-24s %s\n" text m
        | o ->
          let mem2 = Array.make 0x10000 0 in
          String.iteri (fun i c -> mem2.(pc + i) <- Char.code c) o.Zasm.bytes;
          let text2, _ = Z80_disasm.disasm (fun a -> mem2.(a)) pc in
          if text2 <> text then (incr bad; Printf.printf "FAIL %-24s -> %s\n" text text2)
          else begin
            incr ok;
            if String.length o.Zasm.bytes = len
            && List.for_all (fun i -> Char.code o.Zasm.bytes.[i] = mem.(pc + i)) (List.init len Fun.id)
            then incr same_bytes
          end) (List.rev !seqs);
  Printf.printf "roundtrip: %d instructions, %d with the same bytes, %d other encodings, %d DB skipped, %d failed\n"
    !ok !same_bytes (!ok - !same_bytes) !skipped !bad;
  exit (if !bad = 0 then 0 else 1)
