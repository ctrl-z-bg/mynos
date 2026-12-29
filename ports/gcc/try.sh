#!/bin/bash
# GCC tried in MyNOX x86-64 (ports/gcc/build.sh, tools/build-x86_64.sh and
# tools/build-mynox.sh first; KVM): an ext2 disk of 1 GB with
# /usr/local/gcc, commands by SSH: hello in C and C++ (exceptions, threads),
# then GNU hello's configure, make and make -j4, each timed.
# Usage: ports/gcc/try.sh      (PORT: the host's for SSH, 47631)
set -u
root=$(cd "$(dirname "$0")/../.." && pwd); cd "$root"
port=${PORT:-47631} tree=build/x86_64/tree; r=tmp/gcc-try-$port; W=$root/$tree/$r
v=2.12.1
[ -d build/gcc-x86_64/root/usr/local/gcc ] || { echo "try.sh: ports/gcc/build.sh first" >&2; exit 1; }
[ -f build/hello-$v.tar.gz ] || curl -fsSL -o build/hello-$v.tar.gz https://ftp.gnu.org/gnu/hello/hello-$v.tar.gz
echo "8d99142afd92576f30b0cd7cb42a8dc6809998bc5d607d88761f512e26c7db20  build/hello-$v.tar.gz" | sha256sum -c --quiet || exit 1
rm -rf "$W"; mkdir -p "$W/f/etc/secrets/ssh" "$W/f/home/user" "$W/f/local"
printf 'user configure\n' > "$W/f/etc/secrets/ssh/passwd"
cp build/hello-$v.tar.gz "$W/f/home/user/"; cp -a build/gcc-x86_64/root/usr/local/gcc "$W/f/local/"
cat > "$W/f/home/user/a.sh" <<'IN'
export PATH=/usr/local/gcc/bin:$PATH
t() { n=$1; shift; /usr/bin/time -p timeout -s KILL 100 "$@" > /tmp/o 2> /tmp/e; s=$?; echo "gcc: $n: exit $s, $(grep '^real' /tmp/e)"; [ $s = 0 ] || tail -5 /tmp/e; }
mkdir -p /tmp/w; cd /tmp/w
printf '#include <stdio.h>\nint main(void){printf("gcc: C, %%s\\n", __VERSION__);return 0;}\n' > a.c
cat > b.cc <<'X'
#include <iostream>
#include <stdexcept>
#include <thread>
#include <vector>
int main(){ int s=0; std::vector<std::thread> v;
 for(int i=0;i<4;i++) v.emplace_back([&]{ __atomic_fetch_add(&s,1,5); }); for(auto&t:v) t.join();
 try { throw std::runtime_error("caught"); } catch(std::exception& e){ std::cout<<"gcc: C++, "<<e.what()<<", threads "<<s<<std::endl; } }
X
t "a.c, first" gcc -O2 a.c -o a; t "a.c again" gcc -O2 a.c -o a; ./a
t "b.cc, first" g++ -O2 b.cc -o b; t "b.cc again" g++ -O2 b.cc -o b; ./b
cd /tmp; tar xzf /home/user/hello-2.12.1.tar.gz; cd hello-2.12.1
t "hello's configure" ./configure CC=gcc LD=ld AR=ar RANLIB=ranlib
t "hello's make" make; ./hello; make clean > /dev/null 2>&1; t "hello's make -j4" make -j4; ./hello
IN
tools/in-container.sh test sh -c "MODES=0 python3 tools/ext2-disk.py make $tree/$r/d.img 1024 $tree/$r/f" < /dev/null | tail -1
rm -rf "$W/f"
(cd $tree && exec env ARCH=x86_64 KVM=1 SMP=${SMP:-4} MEM=2048 VIRTIO=1 NET=1 DISK=$r/d.img \
    NETDEV=user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22 tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd systems/mynox/ramdisk.dsk \
    -- -display none -serial null -serial file:$r/serial) > "$W/qemu.log" 2>&1 < /dev/null &
printf '#!/bin/sh\necho configure\n' > "$W/ask"; chmod +x "$W/ask"
S() { SSH_ASKPASS=$W/ask SSH_ASKPASS_REQUIRE=force DISPLAY=none setsid -w ssh -p $port -o StrictHostKeyChecking=no \
    -o UserKnownHostsFile=/dev/null -o PubkeyAuthentication=no -o ConnectTimeout=5 -o LogLevel=ERROR user@127.0.0.1 "$1" < /dev/null 2>&1; }
for i in $(seq 1 30); do sleep 1; S true > /dev/null && break; done
S "sh /home/user/a.sh"
S "sync"
pkill -f "$r/d.im[g]"; sleep 1
rm -rf "$W"
