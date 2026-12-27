# Euterpe, a digital audio workstation (doc/decisions/daw.md): the package
# euterpe (packages/euterpe). Built in the dev container.
#
#   make            euterpe.byte, for MyNOS
#   make test       the core's checks (no input or output), run here (a
#                   64-bit or a 32-bit OCaml: wide_64.ml or wide_32.ml)

CORE = wide.ml wav.ml resample.ml spectrum.ml stretch.ml sf2.ml smf.ml align.ml ride.ml conv.ml fx.ml edit.ml pool.ml mix.ml meter.ml peaks.ml flac.ml project.ml
OCAMLC = ocamlc -use-prims ../mynos-runtime/primitives -I ../mynos-lib/ocaml -I +unix -I +threads -noautolink
MYNOS = ../mynos-lib/ocaml/mynos.cmi ../mynos-lib/ocaml/mynos.cma ../mynos-runtime/primitives

all: euterpe.byte

# what differs by OCaml's word size (mynos-dchy.31): the compiler's own
wide.ml: FORCE
	cp wide_$$(ocamlc -config-var word_size).ml $@.new
	cmp -s $@.new $@ && rm $@.new || mv $@.new $@
FORCE:

euterpe.byte: $(CORE) source.ml play.ml clap.ml duplex.ml euterpe.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ $(CORE) source.ml play.ml clap.ml duplex.ml euterpe.ml

test: $(CORE) test_core.ml test_fx.ml
	mkdir -p host
	cp $(CORE) test_core.ml test_fx.ml host/
	cd host && ocamlc -o test_core $(CORE) test_core.ml && ./test_core
	cd host && ocamlc -o test_fx $(CORE) test_fx.ml && ./test_fx

clean:
	rm -rf *.cm[iox] *.o euterpe.byte host wide.ml

# the FLAC decoder against the reference encoder's files: DIR holds X.wav
# and X-*.flac (flac -0, -8, --lax -l 32, -b 192, -m, from the WAVs)
test-flac: wide.ml wav.ml flac.ml test_flac.ml
	mkdir -p host
	cp wide.ml wav.ml flac.ml test_flac.ml host/
	cd host && ocamlc -o test_flac wide.ml wav.ml flac.ml test_flac.ml && ./test_flac $(DIR)

.PHONY: all test test-flac clean FORCE

# what the effects cost on a board: a native program (in the dev-aarch64
# container, from the tree: tools/build-aarch64.sh "make -C euterpe fxbench"),
# copied to the board and run there
fxbench: wide.ml wav.ml resample.ml spectrum.ml stretch.ml sf2.ml smf.ml align.ml conv.ml fx.ml fxbench.ml
	sh ../tools/ocamlopt-mynos.sh -I +unix unix.cmxa wide.ml wav.ml resample.ml spectrum.ml stretch.ml sf2.ml smf.ml align.ml conv.ml fx.ml fxbench.ml -o fxbench

# the whole mix in parallel (mynos-dchy.32): EUTERPE_DOMAINS=1..N mixbench [seconds] [tracks]
mixbench: wide.ml wav.ml resample.ml spectrum.ml stretch.ml sf2.ml smf.ml align.ml ride.ml conv.ml fx.ml edit.ml pool.ml mix.ml mixbench.ml
	sh ../tools/ocamlopt-mynos.sh -I +unix unix.cmxa wide.ml wav.ml resample.ml spectrum.ml stretch.ml sf2.ml smf.ml align.ml ride.ml conv.ml fx.ml edit.ml pool.ml mix.ml mixbench.ml -o mixbench
