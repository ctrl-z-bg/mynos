(* Contention (mynos-frmu): the Spectrum's ULA delays timed against FUSE.
   tests/z80/contention/ct48.asm, ct128a.asm, ct128b.asm (assembled by
   run.sh): each test synced to an interrupt, a loop counting in HL till
   the next, the count left as 16 attribute cells on its row (paper white
   a 1). The loops: inc hl / jr; in a,(c) on ports 0x00FE, 0x40FE, 0x40FF,
   0x00FF; a read of 0x4000 and a write of 0x5000; push / pop with the
   stack at 0x7000; each in contended memory (0x6000; the 128K's 0xC000
   too, bank 1 paged there in ct128a, bank 0 in ct128b) and not (0x80xx).
   The counts FUSE 1.6.0 gave for the same programs (its screens read the
   same way, 2026-12-31); and with contention off, the counts of a
   machine without it (each loop as fast in contended memory as not).
     contention ROOT DIR   (DIR: the assembled .bin files) *)
let fuse = [
  "ct48", false,
  [ 3118; 3875; 1883; 2283; 1883; 2283; 1851; 2139; 1946; 2324; 1260; 1535; 1453; 1645 ];
  "ct128a", true,
  [ 3180; 3932; 1914; 2291; 1914; 1914; 2291; 1914; 1860; 2147; 1860; 1975; 2358; 1974;
    1285; 1573; 1285; 1460; 1651; 1460 ];
  "ct128b", true,
  [ 3180; 3932; 1914; 2291; 2291; 1914; 2291; 2291; 1860; 2147; 2147; 1975; 2358; 2358;
    1285; 1573; 1573; 1460; 1651; 1651 ] ]

let () =
  let root = Sys.argv.(1) and dir = Sys.argv.(2) in
  let rd f = In_channel.with_open_bin f In_channel.input_all in
  let rom48 = rd (Filename.concat root "packages/zxspectrum/48.rom") in
  let rom128 = rd (Filename.concat root "packages/zxspectrum/128-0.rom")
               ^ rd (Filename.concat root "packages/zxspectrum/128-1.rom") in
  let fails = ref 0 in
  let counts name m128 on rows =
    let m = Spectrum.create ~rom:(if m128 then rom128 else rom48) () in
    Spectrum.set_contention m on;
    String.iteri (fun i c -> Spectrum.poke m Emu_proto.Cpu (0x8000 + i) (Char.code c))
      (rd (Filename.concat dir (name ^ ".bin")));
    let z = Spectrum.z80 m in
    Z80.set z Z80.PC 0x8000; Z80.set z Z80.SP 0x8FF0;
    for _ = 1 to 80 do ignore (Spectrum.run_fast m) done;
    List.init rows (fun r ->
        let v = ref 0 in
        for c = 0 to 15 do
          v := !v * 2 + (if Spectrum.peek m Emu_proto.Cpu (0x5800 + r * 32 + c) = 0x38 then 1 else 0)
        done;
        !v) in
  List.iter (fun (name, m128, want) ->
      let got = counts name m128 true (List.length want) in
      let ok = got = want in
      Printf.printf "%s %s: %d counts %s\n" (if ok then "ok  " else "FAIL") name (List.length want)
        (if ok then "as FUSE's" else
           String.concat " " (List.map2 (fun g w -> if g = w then string_of_int g
                                          else Printf.sprintf "%d(FUSE %d)" g w) got want));
      if not ok then incr fails;
      (* off: a loop as fast in contended memory as in the rest *)
      let off = counts name m128 false (List.length want) in
      let flat = match off with a :: b :: _ -> a = b | _ -> false in
      Printf.printf "%s %s, contention off: inc hl / jr %s\n" (if flat then "ok  " else "FAIL") name
        (match off with a :: b :: _ -> Printf.sprintf "%d and %d" a b | _ -> "?");
      if not flat then incr fails) fuse;
  exit (if !fails = 0 then 0 else 1)
