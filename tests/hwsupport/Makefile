# hwsupport's table on the host (mynos-ypwd): hwsupport/table.ml (plain
# OCaml) and test.ml, with the host's OCaml (the dev container's), run at
# the build (tools/build-all.sh): result.txt says it, "N lines, 0 failed",
# and tools/run-tests.sh's sec_hwsupport checks it (the test container has
# no OCaml). The repository's table read without faults, made-up and QEMU
# devices classified.
#   make test    run it again, and show it
all: result.txt

table.ml: ../../hwsupport/table.ml
	cp $< $@

tabletest.byte: table.ml test.ml
	ocamlc -o $@ table.ml test.ml

result.txt: tabletest.byte ../../system/hwsupport.txt
	ocamlrun ./tabletest.byte ../../system/hwsupport.txt > $@ || true

test: tabletest.byte
	ocamlrun ./tabletest.byte ../../system/hwsupport.txt

clean:
	rm -f *.cm[io] *.byte table.ml result.txt
