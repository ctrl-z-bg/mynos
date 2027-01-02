# MyNOS: the USB's driver (btq.8.2): its common part (usbd.c), its controllers
# (xhci.c, dwc2.c: usbhc.h, doc/decisions/usb.md choice 8)

include ../../mynos.mk
CC = $(MYNOS_CC)

CFLAGS = -Wall -O2 -I../../mynos-lib/include
LDFLAGS = -L../../mynos-lib/lib/ -lmynos $(MYNOS_LDFLAGS)

.PHONY: all clean

all: usbd

OBJS = usbd.o xhci.o dwc2.o ehci.o ohci.o uhci.o

usbd: $(OBJS) ../../mynos-lib/lib/libmynos.a
	$(CC) $(OBJS) -o $@ -lpthread $(LDFLAGS)

%.o: %.c usbhc.h
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -f *~ *.o usbd
