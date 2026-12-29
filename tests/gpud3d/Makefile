# r3d-sim (r3d_sim.c): gpud's CP and 3D engine (services/gpud/radeon_cp.c,
# radeon_shaders.c, included) on the host, against a simulated Evergreen CP
# and a reference of its 3D engine: every packet decoded, the copy's state
# words checked, round 29c's ladder and its lines (mynos-rawl.1):
#   make -C tests/gpud3d && tests/gpud3d/r3d-sim
SRC = ../../services/gpud/radeon_cp.c ../../services/gpud/radeon_shaders.c ../../services/gpud/radeon_regs.h \
	../../services/gpud/radeon_int.h ../../services/gpud/radeon_core.h

all: r3d-sim

r3d-sim: r3d_sim.c $(SRC) Makefile
	cc -O2 -Wall -Wextra -I../../services/gpud -I../../mynos-lib/include -o $@ r3d_sim.c -lpthread -lm

clean:
	rm -f r3d-sim
