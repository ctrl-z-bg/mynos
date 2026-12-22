# emu/1 test (doc/decisions/retro-emulators.md, section 8): the packages
# zxspectrum's, camlboy's and msx's programs, built from their specs'
# sources, and emutest.byte, emutest_gb.byte, emutest_msx.byte, which
# drive them through emu/1; a disk with them, their ROMs and games, made
# with mkfs.fat and mtools; the MSX2's C-BIOS and a test ROM of
# tests/msx/rom with openMSX's results (emutest_msx.byte msx2). Built in the dev container
# (tools/build-all.sh); run by tools/run-tests.sh (sec_emu).

# (run in a folder below this one)
OCAMLC = ocamlc -use-prims ../../../mynos-runtime/primitives -I ../../../mynos-lib/ocaml
MYNOS = ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives
SPEC = ../../packages/zxspectrum/spec
ZX = $(shell . $(SPEC); for f in $$SOURCES; do echo ../../packages/zxspectrum/$$f; done)

MSX_SPEC = ../../packages/msx/spec
MSX = $(shell . $(MSX_SPEC); for f in $$SOURCES; do echo ../../packages/msx/$$f; done)

CB_SPEC = ../../packages/camlboy/spec
CB = $(shell . $(CB_SPEC); for f in $$SOURCES; do echo ../../third_party/camlboy/src/$$f; done)

all: emu.img

zxspectrum.byte: $(ZX) $(SPEC) $(MYNOS)
	rm -rf zx && mkdir zx && cp $(ZX) zx/
	cd zx && $(OCAMLC) -I +unix -I +threads -noautolink mynos.cma unix.cma threads.cma \
	  -o ../$@ $(notdir $(ZX))
	rm -rf zx

emutest.byte: emutest.ml ../../packages/retro/emu_proto.mli ../../packages/retro/emu_proto.ml $(MYNOS)
	rm -rf et && mkdir et && cp ../../packages/retro/emu_proto.mli ../../packages/retro/emu_proto.ml emutest.ml et/
	cd et && $(OCAMLC) mynos.cma -o ../$@ emu_proto.mli emu_proto.ml emutest.ml
	rm -rf et

camlboy.byte: $(CB) $(CB_SPEC) $(MYNOS)
	rm -rf cb && mkdir cb && cp $(CB) cb/
	cd cb && $(OCAMLC) -I +unix -I +threads -noautolink mynos.cma unix.cma threads.cma \
	  -o ../$@ $(notdir $(CB))
	rm -rf cb

emutest_gb.byte: emutest_gb.ml ../../packages/retro/emu_proto.mli ../../packages/retro/emu_proto.ml $(MYNOS)
	rm -rf eg && mkdir eg && cp ../../packages/retro/emu_proto.mli ../../packages/retro/emu_proto.ml emutest_gb.ml eg/
	cd eg && $(OCAMLC) mynos.cma -o ../$@ emu_proto.mli emu_proto.ml emutest_gb.ml
	rm -rf eg

# the link cable (mynos-wsnk): its test, with linktest.gb (gblink/make.py)
emutest_gblink.byte: emutest_gblink.ml ../../packages/retro/emu_proto.mli ../../packages/retro/emu_proto.ml $(MYNOS)
	rm -rf el && mkdir el && cp ../../packages/retro/emu_proto.mli ../../packages/retro/emu_proto.ml emutest_gblink.ml el/
	cd el && $(OCAMLC) mynos.cma -o ../$@ emu_proto.mli emu_proto.ml emutest_gblink.ml
	rm -rf el

# the Spectranet (mynos-rpxa): its test (its installer the owner's, given by tools/run-tests.sh)
emutest_snet.byte: emutest_snet.ml ../../packages/retro/emu_proto.mli ../../packages/retro/emu_proto.ml $(MYNOS)
	rm -rf es && mkdir es && cp ../../packages/retro/emu_proto.mli ../../packages/retro/emu_proto.ml emutest_snet.ml es/
	cd es && $(OCAMLC) -I +unix -I +threads -noautolink mynos.cma unix.cma threads.cma -o ../$@ emu_proto.mli emu_proto.ml emutest_snet.ml
	rm -rf es

msx.byte: $(MSX) $(MSX_SPEC) $(MYNOS)
	rm -rf mx && mkdir mx && cp $(MSX) mx/
	cd mx && $(OCAMLC) -I +unix -I +threads -noautolink mynos.cma unix.cma threads.cma \
	  -o ../$@ $(notdir $(MSX))
	rm -rf mx

emutest_msx.byte: emutest_msx.ml ../../packages/retro/emu_proto.mli ../../packages/retro/emu_proto.ml $(MYNOS)
	rm -rf em && mkdir em && cp ../../packages/retro/emu_proto.mli ../../packages/retro/emu_proto.ml emutest_msx.ml em/
	cd em && $(OCAMLC) mynos.cma -o ../$@ emu_proto.mli emu_proto.ml emutest_msx.ml
	rm -rf em

emu.img: zxspectrum.byte emutest.byte emutest_snet.byte camlboy.byte emutest_gb.byte emutest_gblink.byte gblink/linktest.gb msx.byte emutest_msx.byte \
  ../../packages/zxspectrum/48.rom ../../packages/zxspectrum/if1-2.rom ../../third_party/glazx/glazx48.tap \
  ../../third_party/tobutobugirl/tobutobugirl.gb ../../third_party/cbios/cbios_main_msx1.rom \
  ../../third_party/cbios/cbios_logo_msx1.rom ../../third_party/westen/westen.rom \
  ../../third_party/cbios/cbios_main_msx2.rom ../../third_party/cbios/cbios_logo_msx2.rom \
  ../../third_party/cbios/cbios_sub.rom ../msx/rom/vdp.rom ../msx/rom/vdp.expect
	rm -f $@
	mkfs.fat -C -F 32 $@ 65536 >/dev/null
	../../tools/disk-folders.sh $@
	mmd -i $@ ::/home/user/zx ::/home/user/zx/games
	mcopy -i $@ zxspectrum.byte emutest.byte emutest_snet.byte ../../packages/zxspectrum/48.rom ../../packages/zxspectrum/if1-2.rom ::/home/user/zx/
	mcopy -i $@ ../../third_party/glazx/glazx48.tap ::/home/user/zx/games/glazx.tap
	mmd -i $@ ::/home/user/gb ::/home/user/gb/games
	mcopy -i $@ camlboy.byte emutest_gb.byte emutest_gblink.byte ::/home/user/gb/
	mcopy -i $@ ../../third_party/tobutobugirl/tobutobugirl.gb ::/home/user/gb/games/
	mcopy -i $@ gblink/linktest.gb ::/home/user/gb/games/linktest.gb
	mcopy -i $@ gblink/linktest.gb ::/home/user/gb/games/linkalone.gb
	mmd -i $@ ::/home/user/msx ::/home/user/msx/games
	mcopy -i $@ msx.byte emutest_msx.byte ../../third_party/cbios/cbios_main_msx1.rom \
	  ../../third_party/cbios/cbios_logo_msx1.rom ../../third_party/cbios/cbios_main_msx2.rom \
	  ../../third_party/cbios/cbios_logo_msx2.rom ../../third_party/cbios/cbios_sub.rom \
	  ../msx/rom/vdp.expect ::/home/user/msx/
	mcopy -i $@ ../../third_party/westen/westen.rom ../msx/rom/vdp.rom ::/home/user/msx/games/

clean:
	rm -rf zx et es cb eg el mx em zxspectrum.byte emutest.byte emutest_snet.byte camlboy.byte emutest_gb.byte emutest_gblink.byte msx.byte emutest_msx.byte emu.img
