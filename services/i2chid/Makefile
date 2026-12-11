# MyNOS: i2chid, a touchpad on I2C, HID over I2C (mynos-gx3x.7)

include ../../mynos.mk
CC = $(MYNOS_CC)

CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: i2chid

i2chid: i2chid.o ../../mynos-lib/lib/libmynos.a
	$(CC) i2chid.o -o $@ $(LDFLAGS)

%.o: %.c
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o i2chid
