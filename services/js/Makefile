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

domcopy.o: domcopy.c domcopy.h
	$(CC) $(CFLAGS) -c domcopy.c -o $@

jsd: jsd.c domcopy.h webcrypto.o jscache.o domcopy.o $(QJS_OBJ) libmbedcrypto.a ../../mynos-lib/lib/libmynos.a
	$(CC) $(CFLAGS) -I$(QJS) -c jsd.c -o jsd.o
	$(CC) jsd.o webcrypto.o jscache.o domcopy.o $(QJS_OBJ) libmbedcrypto.a -o $@ -lm $(LDFLAGS)

clean:
	rm -rf *.o *.a mbedtls jsd
