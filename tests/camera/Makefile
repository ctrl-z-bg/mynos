# testcam: a camera for the tests (Ariadne's getUserMedia video, calls'
# video sent), built like the services (musl, libmynos): a package's service
include ../../mynos.mk
CC = $(MYNOS_CC)
CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

all: testcam camwatch

testcam.o: testcam.c ../../mynos-lib/include/mynos_camera.h

testcam: testcam.o ../../mynos-lib/lib/libmynos.a
	$(CC) testcam.o -o testcam -lpthread $(LDFLAGS)

# the camera shown through mediad for a while, its pictures counted by the logs
camwatch: camwatch.o ../../mynos-lib/lib/libmynos.a
	$(CC) camwatch.o -o camwatch $(LDFLAGS)

clean:
	rm -f *~ *.o testcam camwatch
