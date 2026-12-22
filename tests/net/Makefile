# the build host's strip, or the target's (AArch64: aarch64-linux-gnu-strip)
STRIP ?= strip
# Network test: a RAM disk with the runtime, netd, init.byte
# (net_test.ml), the test authority's certificate, and llmd with its
# test configuration. Built in the dev container (tools/build-all.sh).

include ../../mynos.mk

OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml
MYNOS = ../../mynos-lib/ocaml/mynos.cma ../../mynos-runtime/primitives

all: ramdisk.dsk

init.byte: net_test.ml $(MYNOS)
	$(OCAMLC) mynos.cma -o $@ net_test.ml

net_child.byte: net_child.ml $(MYNOS)
	$(OCAMLC) -I +unix -noautolink mynos.cma unix.cma -o $@ net_child.ml

# BSD sockets from C (mynos-t9l)
sockets: sockets.c ../../mynos-lib/lib/libmynos.a
	$(MYNOS_CC) -Wall -Os -I../../mynos-lib/include sockets.c -o $@ \
		-L../../mynos-lib/lib -lmynos $(MYNOS_LDFLAGS)
	$(STRIP) $@

# sockets after a fork (mynos-otuj.2)
forksock: forksock.c ../../mynos-lib/lib/libmynos.a
	$(MYNOS_CC) -Wall -Os -I../../mynos-lib/include forksock.c -o $@ \
		-L../../mynos-lib/lib -lmynos $(MYNOS_LDFLAGS)
	$(STRIP) $@

# descriptors beyond read and write: eventfd, pread... (mynos-2hbb)
fdio: fdio.c ../../mynos-lib/lib/libmynos.a
	$(MYNOS_CC) -Wall -Os -I../../mynos-lib/include fdio.c -o $@ \
		-L../../mynos-lib/lib -lmynos $(MYNOS_LDFLAGS)
	$(STRIP) $@

ocamlrun: ../../mynos-runtime/ocamlrun
	$(STRIP) -o $@ $<

netd: ../../services/net/netd
	$(STRIP) -o $@ $<

# netd trusts the test authority (tls/ca.pem), as /share/cacert.pem
cacert.pem: tls/ca.pem
	cp $< $@

llmd.byte: ../../services/llm/llmd.byte
	cp $< $@

sh.byte: ../../sh/sh.byte
	cp $< $@

agent.byte: ../../agent/agent.byte
	cp $< $@

tmpfs.byte: ../../services/tmpfs/tmpfs.byte
	cp $< $@

approvalsd.byte: ../../services/approvals/approvalsd.byte
	cp $< $@

telegramd.byte: ../../services/telegram/telegramd.byte
	cp $< $@

agentd.byte: ../../services/agentd/agentd.byte
	cp $< $@

boardd.byte: ../../services/board/boardd.byte
	cp $< $@

agents.byte: ../../gui/agents.byte
	cp $< $@

fakebridge.byte: fakebridge.ml $(MYNOS)
	$(OCAMLC) -I +unix -I +threads -noautolink mynos.cma unix.cma threads.cma -o $@ fakebridge.ml

ask-yes.txt:
	echo y > $@

ask-no.txt:
	echo n > $@

FILES = init.byte net_child.byte ocamlrun netd cacert.pem llmd.byte llm-test.env \
	sh.byte ask-yes.txt ask-no.txt agent.byte tmpfs.byte sockets fdio forksock approvalsd.byte telegramd.byte fakebridge.byte agentd.byte boardd.byte agents.byte

# (the system's folders for what the programs name by path: /bin/sh.byte,
# /bin/mount.byte, /share/cacert.pem; mynos-ewyy.9)
ramdisk.dsk: $(FILES) ../../services/mount/mountd ../../system/fstab ../../system/profiles/task ../../mounts/mount.byte
	../../services/fs/memrofs/tool/createDisk $(filter-out sh.byte cacert.pem,$(FILES)) \
	  bin/sh.byte=sh.byte share/cacert.pem=cacert.pem ../../services/mount/mountd \
	  bin/mount.byte=../../mounts/mount.byte etc/fstab=../../system/fstab \
	  etc/profiles/task=../../system/profiles/task >/dev/null

clean:
	rm -f *.cm[io] *.byte ocamlrun netd cacert.pem ramdisk.dsk ask-yes.txt ask-no.txt sockets fdio forksock
