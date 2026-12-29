# uvd-sim (uvd_sim.c): gpud's UVD module (services/gpud/radeon_uvd.c,
# included) on the host, against a simulated UVD: its commands checked as
# Linux's radeon_uvd_cs_parse checks them, its pictures' display order;
# over H.264 streams in Annex B with access unit delimiters (as
# tests/media/h264parse-check.py makes them):
#   make -C tests/uvd && tests/uvd/uvd-sim FILE.h264
SRC = ../../services/gpud/radeon_uvd.c ../../services/gpud/radeon_uvd_msg.h ../../services/media/h264parse.c \
	../../services/media/h264parse.h ../../services/media/decode1.h ../../services/gpud/radeon_core.h

all: uvd-sim

uvd-sim: uvd_sim.c $(SRC) Makefile
	cc -O2 -Wall -Wextra -I../../services/gpud -I../../mynos-lib/include -o $@ uvd_sim.c -lpthread

clean:
	rm -f uvd-sim
