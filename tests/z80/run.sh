#!/bin/sh
# The Z80's tests (packages/retro/z80.ml), in the dev container, as
# bytecode (no native compiler there): FUSE's tests (seconds), the
# disassembler's, then zexdoc and zexall (about 25 minutes each, at the
# same time); the Spectrum 128K (m128.ml, seconds). tests/z80/README.md
# says where they come from.
#   tests/z80/run.sh          FUSE's, the disassembler's, the 128K's
#   tests/z80/run.sh zex      zexdoc and zexall too
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
exec "$root/tools/in-container.sh" dev sh -euc '
cd tests/z80
rm -rf _t && mkdir _t
cp ../../packages/retro/z80.mli ../../packages/retro/z80.ml ../../packages/zxspectrum/z80_config.ml \
   ../../packages/retro/z80_disasm.mli ../../packages/retro/z80_disasm.ml \
   fuse.ml disasm.ml cpm.ml _t/
cd _t
ocamlc z80_config.ml z80.mli z80.ml fuse.ml -o fuse.byte
ocamlc z80_config.ml z80.mli z80.ml z80_disasm.mli z80_disasm.ml disasm.ml -o disasm.byte
ocamlc -I +unix unix.cma z80_config.ml z80.mli z80.ml cpm.ml -o cpm.byte
ocamlrun fuse.byte ../tests.in ../tests.expected | tail -1
# again with contention: every cycle at the T-state FUSE lists (mynos-frmu)
CONTENTION=1 ocamlrun fuse.byte ../tests.in ../tests.expected | tail -1 | sed "s/^fuse:/fuse, cycle by cycle:/"
# again on the core as the MSX builds it, without contention (its
# z80_config.ml: the tests folded away, mynos-frmu.1)
mkdir msxcore && cp z80.mli z80.ml fuse.ml msxcore/ && cp ../../../packages/msx/z80_config.ml msxcore/
(cd msxcore && ocamlc z80_config.ml z80.mli z80.ml fuse.ml -o fuse.byte &&
 ocamlrun fuse.byte ../../tests.in ../../tests.expected | tail -1 | sed "s/^fuse:/fuse, built for the MSX:/")
ocamlrun disasm.byte | tail -1
# the Spectrum 128K (Emu_proto: its type of space only)
for f in ula beeper keyboard tape snapshot rzx spectrum; do cp ../../../packages/zxspectrum/$f.mli ../../../packages/zxspectrum/$f.ml .; done
cp ../../../packages/zeta/src/inflate.ml .
cp ../../../packages/retro/png.ml ../../../packages/retro/ay8910.mli ../../../packages/retro/ay8910.ml ../m128.ml .
# (its interfaces too: the Interface 1, the DivIDE, the Spectranet and its
# W5100, Net a stand-in on the host, tests/zeta/net_host.ml: no network)
cp ../../../packages/zxspectrum/if1.ml ../../../packages/zxspectrum/divide.ml ../../../packages/zxspectrum/spectranet.ml \
  ../../../packages/retro/w5100.ml .
cp ../../zeta/net_host.ml net.ml
echo "type space = Cpu | Ram | Vram | Rom" > emu_proto.mli; cp emu_proto.mli emu_proto.ml
ocamlc -I +unix -I +threads unix.cma threads.cma z80_config.ml z80.mli z80.ml png.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml ula.mli ula.ml beeper.mli beeper.ml \
  keyboard.mli keyboard.ml if1.ml divide.ml net.ml w5100.ml spectranet.ml \
  tape.mli tape.ml inflate.ml snapshot.mli snapshot.ml rzx.mli rzx.ml spectrum.mli spectrum.ml m128.ml -o m128.byte
ocamlrun m128.byte /mynos
# contention against the counts FUSE gave (tests/z80/contention.ml)
cp ../../../packages/zeta/asm/zasm.mli ../../../packages/zeta/asm/zasm.ml ../../../packages/zeta/asm/zasm_main.ml ../contention.ml .
ocamlc zasm.mli zasm.ml zasm_main.ml -o zasm.byte
for n in ct48 ct128a ct128b; do ocamlrun zasm.byte --raw=$n.bin ../contention/$n.asm >/dev/null; done
ocamlc -I +unix -I +threads unix.cma threads.cma z80_config.ml z80.mli z80.ml png.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml ula.mli ula.ml beeper.mli beeper.ml \
  keyboard.mli keyboard.ml if1.ml divide.ml net.ml w5100.ml spectranet.ml \
  tape.mli tape.ml inflate.ml snapshot.mli snapshot.ml rzx.mli rzx.ml spectrum.mli spectrum.ml contention.ml -o contention.byte
ocamlrun contention.byte /mynos .
if [ "${1:-}" = zex ]; then
  ocamlrun cpm.byte ../zexdoc.com > zexdoc.out 2>&1 &
  ocamlrun cpm.byte ../zexall.com > zexall.out 2>&1
  wait
  for f in zexdoc zexall; do echo "$f: $(grep -c "  OK" $f.out) OK, $(grep -c ERROR $f.out) ERROR; $(tail -1 $f.out)"; done
fi
' sh "$@"
