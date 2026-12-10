# testcam: a camera for the tests (Ariadne's getUserMedia video, calls'
# video sent), built like the services (musl, libmynos): a package's service
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: testcam

testcam.o: testcam.c ../../mynos-lib/include/mynos_camera.h

testcam: testcam.o ../../mynos-lib/lib/libmynos.a
	$(CC) testcam.o -o testcam -lpthread $(LDFLAGS)

clean:
	rm -f *~ *.o testcam
