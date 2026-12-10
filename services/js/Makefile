# jsd: the JavaScript service, QuickJS-ng (third_party/quickjs-ng;
# doc/decisions/browser.md, M6). Built by tools/build-all.sh.

include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

QJS = ../../third_party/quickjs-ng
QJS_SRC = quickjs.c libregexp.c libunicode.c dtoa.c
QJS_OBJ = $(addprefix qjs-, $(QJS_SRC:.c=.o))

# mbedTLS (third_party/mbedtls): Web Cryptography's primitives
# (webcrypto.c), an archive (only the modules called are linked)
MBEDTLS = ../../third_party/mbedtls
MBEDTLS_SRC = $(filter-out $(MBEDTLS)/library/ssl% $(MBEDTLS)/library/x509% $(MBEDTLS)/library/net_sockets.c \
	$(MBEDTLS)/library/mps%, $(wildcard $(MBEDTLS)/library/*.c))
MBEDTLS_OBJ = $(patsubst $(MBEDTLS)/library/%.c,mbedtls/%.o,$(MBEDTLS_SRC))
MBEDTLS_CFLAGS = -I$(MBEDTLS)/include -I. -DMBEDTLS_USER_CONFIG_FILE='"mbedtls_jsd.h"'

all: jsd

qjs-%.o: $(QJS)/%.c $(wildcard $(QJS)/*.h)
	$(CC) -O2 -w -D_GNU_SOURCE -DQUICKJS_NG_BUILD -I$(QJS) -c $< -o $@

mbedtls/%.o: $(MBEDTLS)/library/%.c mbedtls_jsd.h
	@mkdir -p mbedtls
	$(CC) -O2 -w $(MBEDTLS_CFLAGS) -c $< -o $@

libmbedcrypto.a: $(MBEDTLS_OBJ)
	rm -f $@; ar rcs $@ $(MBEDTLS_OBJ)

webcrypto.o: webcrypto.c webcrypto.h mbedtls_jsd.h
	$(CC) $(CFLAGS) -D_GNU_SOURCE -I$(QJS) $(MBEDTLS_CFLAGS) -c webcrypto.c -o $@

jscache.o: jscache.c jscache.h
	$(CC) $(CFLAGS) -D_GNU_SOURCE -I$(QJS) -c jscache.c -o $@

JSD_OBJ = webcrypto.o jscache.o $(QJS_OBJ) libmbedcrypto.a

ifeq ($(MYNOS_OCAMLOPT),)
# i386 (no native OCaml): QuickJS alone, the DOM Ariadne's over IPC
jsd: jsd.c $(JSD_OBJ) ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -I$(QJS) -c jsd.c -o jsd.o
	$(CC) jsd.o $(JSD_OBJ) -o $@ -lm $(LDFLAGS)
else
# the 64-bit builds (doc/decisions/libdom.md, mynos-cizl): OCaml's native
# runtime and Ariadne's core (its DOM: through dom_api.ml) linked into
# jsd, compiled in dom/ (not beside Ariadne's own bytecode build), linked
# as tools/ocamlopt-mynos.sh links a native program
ARIADNE = ../../ariadne
CORE = argb sha1 par url request encoding_data encoding entities_data tokenizer dom nodes xml \
	treebuilder html text css css_data cssgrammar selector style ttf inflate brotli_data brotli \
	woff2 fonts forms cookies httpcache webvtt snap core_digest dom_api
CORE_SRC = $(foreach m,$(CORE),$(wildcard $(ARIADNE)/$(m).mli) $(ARIADNE)/$(m).ml)
OCAML_WHERE := $(shell $(MYNOS_OCAMLOPT) -where)
GENERATED = argb.ml sha1.ml brotli_data.ml encoding_data.ml entities_data.ml core_digest.ml

# Ariadne's generated sources (its Makefile's), made again at each build
# as Ariadne's are; jsd linked again with them
ariadne-generated:
	$(MAKE) -s -C $(ARIADNE) $(GENERATED)

jsd: ariadne-generated jsd.c jsdom.ml $(JSD_OBJ) $(wildcard $(CORE_SRC)) ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -D_GNU_SOURCE -DJSD_OCAML -I$(OCAML_WHERE) -I$(QJS) -c jsd.c -o jsd.o
	rm -rf dom; mkdir dom; cp $(CORE_SRC) jsdom.ml dom/
	cd dom && $(MYNOS_OCAMLOPT) -I +unix -I +threads unix.cmxa threads.cmxa \
	    $(notdir $(CORE_SRC)) jsdom.ml ../jsd.o $(addprefix ../,$(JSD_OBJ)) \
	    -ccopt "$(MYNOS_LDFLAGS)" -cclib "-lm -lasmrun -L$(CURDIR)/../../mynos-lib/lib -lmynos" -o ../$@
	rm -rf dom

.PHONY: ariadne-generated
endif

clean:
	rm -rf *.o *.a mbedtls jsd dom
