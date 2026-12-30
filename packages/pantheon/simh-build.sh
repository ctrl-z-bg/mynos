# pdp11, open-simh 4.1.0's (MIT), alone: no video, network, readline or
# outside commands at its start, and its measures of the machine's speed
# shortened (0.97 s to start became 0.10). In the pkgsrc trial's container,
# with pkgsrc's source of emulators/open-simh unpacked in /t/simh.
# Usage: simh-build.sh HOST|MYNOS OUT      (x86-64)
set -e; cd /t/simh/simh-*/; [ -f .fast ] || { sed -i 's/SIM_PRE_CALIBRATE_MIN_MS    100/SIM_PRE_CALIBRATE_MIN_MS    20/' sim_timer.h; grep -n "define *sleep1Samples\|SIM_INITIAL_IPS\b.*[0-9]\|sim_vm_initial_ips *=" sim_timer.[ch] PDP11/pdp11_cpu.c scp.c; sed -i 's/\(define *sleep1Samples *\)[0-9]*/\110/' sim_timer.c sim_timer.h; touch .fast; }
sed -i 's|define SIM_INITIAL_IPS 5000000|define SIM_INITIAL_IPS 200000|' sim_timer.h; sed -i 's/clock_start + 100)/clock_start + 10)/; s/sim_rom_delay = 0;/sim_rom_delay = 1;/' sim_timer.c; sed -i 's/^show_version (stdnul, NULL, NULL, 1, NULL);.*/;/' scp.c; grep -n 'clock_start + 10)\|sim_rom_delay = ' sim_timer.c
P="fp cpu dz cis lp rk rl rp rx stddev sys tc tm ts io rq tq pclk ry pt hk xq xu vh rh tu cpumod cr rf dl ta rc kg ke dc dmc kmc dup rs vt td io_lib rom ch dh ng daz tv mb rr"; F=; for p in $P; do F="$F PDP11/pdp11_$p.c"; done
C=gcc; [ $1 = MYNOS ] && C=/t/tooldir/bin/x86_64-pc-linux-musl-gcc
mkdir -p /t/simh/o-$1; for f in $F scp.c sim_console.c sim_fio.c sim_timer.c sim_sock.c sim_tmxr.c sim_ether.c sim_tape.c sim_disk.c sim_serial.c sim_video.c sim_imd.c sim_card.c; do echo $f; done | xargs -P 24 -I{} sh -c "$C -std=gnu99 -U__STRICT_ANSI__ -O2 -DNDEBUG=1 -fno-strict-overflow -DSIM_BUILD_TOOL=mynos -I . -I PDP11 -D_GNU_SOURCE -D_LARGEFILE64_SOURCE -DHAVE_UTIME -DHAVE_GLOB -DVM_PDP11 -w -c {} -o /t/simh/o-$1/\$(basename {} .c).o"
$C -o $2 /t/simh/o-$1/*.o -lm -lpthread; ls -la $2; file $2 | cut -c1-200
