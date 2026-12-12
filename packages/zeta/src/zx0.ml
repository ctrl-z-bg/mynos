(* ZX0: Einar Saukas's compressor (github.com/einar-saukas/ZX0, its
   optimize.c and compress.c), its format 2, forward, in its quick mode's window (2176
   bytes back): the data the runtime's zx_dzx0 (his dzx0_standard)
   decompresses. Its blocks kept by the garbage collector, not counted.

   (c) Copyright 2021 by Einar Saukas. All rights reserved.

   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions are met:
       * Redistributions of source code must retain the above copyright
         notice, this list of conditions and the following disclaimer.
       * Redistributions in binary form must reproduce the above copyright
         notice, this list of conditions and the following disclaimer in the
         documentation and/or other materials provided with the distribution.
       * The name of its author may not be used to endorse or promote products
         derived from this software without specific prior written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
   ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
   WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
   DISCLAIMED. IN NO EVENT SHALL <COPYRIGHT HOLDER> BE LIABLE FOR ANY
   DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
   (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
   LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
   ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
   (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
   SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE. *)

type block = { bits : int; index : int; offset : int; chain : block option }

let initial_offset = 1
let quick_offset = 2176

let elias_gamma_bits v =
  let rec go v b = if v > 1 then go (v lsr 1) (b + 2) else b in go v 1

(* the cheapest way to each byte (optimize.c) *)
let optimize (input : string) =
  let n = String.length input in
  let ceiling i = if i > quick_offset then quick_offset else if i < initial_offset then initial_offset else i in
  let max_off = ceiling (n - 1) in
  let last_literal = Array.make (max_off + 1) None and last_match = Array.make (max_off + 1) None in
  let optimal = Array.make n None in
  let match_length = Array.make (max_off + 1) 0 and best_length = Array.make (max n 3) 0 in
  if n > 2 then best_length.(2) <- 2;
  let get o = match o with Some b -> b | None -> assert false in
  last_match.(initial_offset) <- Some { bits = -1; index = -1; offset = initial_offset; chain = None };
  for index = 0 to n - 1 do
    let best_length_size = ref 2 in
    let max_offset = ceiling index in
    let better b = match optimal.(index) with None -> true | Some o -> o.bits > b in
    for offset = 1 to max_offset do
      if index <> 0 && index >= offset && input.[index] = input.[index - offset] then begin
        (* copy from the last offset *)
        (match last_literal.(offset) with
         | Some ll ->
           let length = index - ll.index in
           let bits = ll.bits + 1 + elias_gamma_bits length in
           let b = { bits; index; offset; chain = Some ll } in
           last_match.(offset) <- Some b;
           if better bits then optimal.(index) <- Some b
         | None -> ());
        (* copy from a new offset *)
        match_length.(offset) <- match_length.(offset) + 1;
        if match_length.(offset) > 1 then begin
          if !best_length_size < match_length.(offset) then begin
            let bits = ref ((get optimal.(index - best_length.(!best_length_size))).bits
                            + elias_gamma_bits (best_length.(!best_length_size) - 1)) in
            while !best_length_size < match_length.(offset) do
              incr best_length_size;
              let s = !best_length_size in
              let bits2 = (get optimal.(index - s)).bits + elias_gamma_bits (s - 1) in
              if bits2 <= !bits then (best_length.(s) <- s; bits := bits2)
              else best_length.(s) <- best_length.(s - 1)
            done
          end;
          let length = best_length.(match_length.(offset)) in
          let from = get optimal.(index - length) in
          let bits = from.bits + 8 + elias_gamma_bits ((offset - 1) / 128 + 1) + elias_gamma_bits (length - 1) in
          let stale = match last_match.(offset) with None -> true | Some lm -> lm.index <> index || lm.bits > bits in
          if stale then begin
            let b = { bits; index; offset; chain = Some from } in
            last_match.(offset) <- Some b;
            if better bits then optimal.(index) <- Some b
          end
        end
      end else begin
        (* copy literals *)
        match_length.(offset) <- 0;
        match last_match.(offset) with
        | Some lm ->
          let length = index - lm.index in
          let bits = lm.bits + 1 + elias_gamma_bits length + length * 8 in
          let b = { bits; index; offset = 0; chain = Some lm } in
          last_literal.(offset) <- Some b;
          if better bits then optimal.(index) <- Some b
        | None -> ()
      end
    done
  done;
  get optimal.(n - 1)

(* the stream (compress.c, forward, not inverted) *)
let compress (input : string) =
  if input = "" then invalid_arg "Zx0.compress: nothing";
  let optimal = optimize input in
  let rec unchain b acc = match b.chain with Some c -> unchain c (b :: acc) | None -> b :: acc in
  let blocks = unchain optimal [] in
  let out = Bytes.make ((optimal.bits + 25) / 8) '\000' and len = ref 0 in
  let bit_index = ref 0 and bit_mask = ref 0 and backtrack = ref true in
  let write_byte v = Bytes.set out !len (Char.chr (v land 255)); incr len in
  let orb i m = Bytes.set out i (Char.chr (Char.code (Bytes.get out i) lor m)) in
  let write_bit v =
    if !backtrack then begin
      if v then orb (!len - 1) 1;
      backtrack := false
    end else begin
      if !bit_mask = 0 then (bit_mask := 128; bit_index := !len; write_byte 0);
      if v then orb !bit_index !bit_mask;
      bit_mask := !bit_mask lsr 1
    end in
  (* (ZX0 2's format: the new offset's high part and the end inverted) *)
  let elias ?(invert = false) v =
    let i = ref 2 in
    while !i <= v do i := !i lsl 1 done;
    i := !i lsr 1;
    while (i := !i lsr 1; !i > 0) do write_bit false; write_bit ((v land !i <> 0) <> invert) done;
    write_bit true in
  let input_index = ref 0 and last_offset = ref initial_offset in
  let rec go prev = function
    | [] -> ()
    | b :: rest ->
      let length = b.index - prev.index in
      if b.offset = 0 then begin
        write_bit false; elias length;
        for _ = 1 to length do write_byte (Char.code input.[!input_index]); incr input_index done
      end else if b.offset = !last_offset then begin
        write_bit false; elias length; input_index := !input_index + length
      end else begin
        write_bit true;
        elias ~invert:true ((b.offset - 1) / 128 + 1);
        write_byte ((127 - (b.offset - 1) mod 128) lsl 1);
        backtrack := true;
        elias (length - 1);
        input_index := !input_index + length;
        last_offset := b.offset
      end;
      go b rest in
  (match blocks with first :: rest -> go first rest | [] -> ());
  write_bit true; elias ~invert:true 256;
  Bytes.sub_string out 0 !len
