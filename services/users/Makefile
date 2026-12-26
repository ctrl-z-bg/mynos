# userd, the users (doc/decisions/users.md), and login and su, which make
# themselves a user's through it. Built in the dev container
# (tools/build-all.sh), on the system RAM disk.
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)
OCAMLC = ocamlc -use-prims ../../mynos-runtime/primitives -I ../../mynos-lib/ocaml \
	-I +unix -I +threads -noautolink
MYNOS = ../../mynos-lib/ocaml/mynos.cmi ../../mynos-lib/ocaml/mynos.cma \
	../../mynos-runtime/primitives

all: userd.byte user.byte login su sudo

userd.byte: userd.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma threads.cma -o $@ userd.ml

user.byte: user.ml $(MYNOS)
	$(OCAMLC) mynos.cma unix.cma -o $@ user.ml

login: login.o ../../mynos-lib/lib/libmynos.a
	$(CC) login.o -o login $(LDFLAGS)
su sudo: login
	cp login $@

clean:
	rm -f *.cm[io] *.byte *.o login su sudo
