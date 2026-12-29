#!/bin/sh
# uvd-linux-dump.sh (mynos-rawl.2): what Linux's radeon sets for a Radeon
# Palm's UVD (the Samsung 305U's Lubuntu, the ASUS X501U), read only, for
# gpud's UVD module: the clocks' dividers Linux gets from AtomBIOS (CG_VCLK_CNTL,
# CG_DCLK_CNTL: /etc/drivers/uvdclk takes them), the UVD's registers
# while it decodes, the power state, the video BIOS (the VFCT table:
# AtomBIOS's tables, ComputeMemoryEnginePLL among them).
#
#   sudo sh uvd-linux-dump.sh [CLIP.mp4] > uvd-linux.txt
#
# CLIP: an H.264 file decoded meanwhile through VA-API (ffmpeg -hwaccel
# vaapi, or mpv --hwdec=vaapi), so that the UVD runs while its registers
# are read (the stick's /home/user/uvd/play.mp4). Nothing is written to
# the GPU: its register BAR is mapped from sysfs (resource2) and read
# 32 bits at a time; the UVD's own registers only while a clip decodes
# (an idle UVD is not clocked). The video BIOS goes to uvd-vbios.bin
# beside the output.
set -u
echo "== uvd-linux-dump.sh, $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
uname -a
dev=$(for d in /sys/bus/pci/devices/*; do
        [ "$(cat "$d/vendor")" = 0x1002 ] && case $(cat "$d/class") in 0x03*) echo "${d##*/}"; break ;; esac
      done)
[ -n "$dev" ] || { echo "no AMD display controller"; exit 1; }
echo "== the GPU: $dev, $(cat /sys/bus/pci/devices/$dev/device)"
lspci -nnk -s "$dev" 2>/dev/null
echo "== the kernel's lines"
dmesg 2>/dev/null | grep -iE 'radeon|uvd|\[drm\]|atom' | tail -n 80
echo "== debugfs"
[ -d /sys/kernel/debug/dri ] || mount -t debugfs none /sys/kernel/debug 2>/dev/null
for f in /sys/kernel/debug/dri/*/radeon_pm_info; do [ -f "$f" ] && { echo "-- $f (idle)"; cat "$f"; }; done
for f in /sys/kernel/debug/dri/*/radeon_fence_info; do [ -f "$f" ] && { echo "-- $f"; grep -A3 "ring 5" "$f"; }; done
cat /sys/module/radeon/parameters/dpm 2>/dev/null | sed 's/^/radeon.dpm=/'
cat /sys/module/radeon/parameters/uvd 2>/dev/null | sed 's/^/radeon.uvd=/'

regs() {   # $1: what; $2: 1 to read the UVD's own registers too
python3 - "/sys/bus/pci/devices/$dev/resource2" "$1" "$2" <<'PY'
import ctypes, mmap, os, sys
path, what, uvd = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
fd = os.open(path, os.O_RDWR | os.O_SYNC)       # (mapped to be read 32 bits at a time: nothing written)
m = mmap.mmap(fd, 0x10000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE)
base = ctypes.addressof(ctypes.c_char.from_buffer(m))
def rd(r): return ctypes.c_uint32.from_address(base + r).value
common = [("CG_DCLK_CNTL", 0x610), ("CG_DCLK_STATUS", 0x614), ("CG_VCLK_CNTL", 0x618), ("CG_VCLK_STATUS", 0x61c),
          ("CG_SCRATCH1", 0x820), ("CG_UPLL_FUNC_CNTL(evergreen)", 0x718), ("SRBM_STATUS", 0xe50),
          ("SRBM_SOFT_RESET", 0xe60), ("SRBM_STATUS2", 0xec4), ("MC_VM_FB_LOCATION", 0x2024),
          ("MC_VM_AGP_TOP", 0x2028), ("MC_VM_AGP_BOT", 0x202c), ("MC_VM_SYSTEM_APERTURE_LOW", 0x2034),
          ("MC_VM_SYSTEM_APERTURE_HIGH", 0x2038), ("VM_CONTEXT0_CNTL", 0x1410), ("FUS_MC_ARB_RAMCFG", 0x2768),
          ("HDP_NONSURFACE_BASE", 0x2c04), ("CONFIG_MEMSIZE", 0x5428), ("GB_ADDR_CONFIG", 0x98f8)]
own = [("UVD_UDEC_ADDR_CONFIG", 0xef4c), ("UVD_UDEC_DB_ADDR_CONFIG", 0xef50), ("UVD_UDEC_DBW_ADDR_CONFIG", 0xef54),
       ("UVD_SEMA_CNTL", 0xf400), ("UVD_RB_ARB_CTRL", 0xf480), ("UVD_LMI_EXT40_ADDR", 0xf498), ("UVD_CGC_GATE", 0xf4a8),
       ("UVD_VCPU_CHIP_ID", 0xf4d4), ("UVD_VCPU_CACHE_OFFSET0", 0xf4d8), ("UVD_VCPU_CACHE_SIZE0", 0xf4dc),
       ("UVD_VCPU_CACHE_OFFSET1", 0xf4e0), ("UVD_VCPU_CACHE_SIZE1", 0xf4e4), ("UVD_VCPU_CACHE_OFFSET2", 0xf4e8),
       ("UVD_VCPU_CACHE_SIZE2", 0xf4ec), ("UVD_LMI_CTRL2", 0xf4f4), ("UVD_MASTINT_EN", 0xf500), ("UVD_FW_START", 0xf51c),
       ("UVD_LMI_ADDR_EXT", 0xf594), ("UVD_LMI_CTRL", 0xf598), ("UVD_LMI_SWAP_CNTL", 0xf5b4), ("UVD_MP_SWAP_CNTL", 0xf5bc),
       ("UVD_MPC_SET_MUXA0", 0xf5e4), ("UVD_MPC_SET_MUX", 0xf5f4), ("UVD_VCPU_CNTL", 0xf660), ("UVD_SOFT_RESET", 0xf680),
       ("UVD_RBC_IB_BASE", 0xf684), ("UVD_RBC_IB_SIZE", 0xf688), ("UVD_RBC_RB_BASE", 0xf68c), ("UVD_RBC_RB_RPTR", 0xf690),
       ("UVD_RBC_RB_WPTR", 0xf694), ("UVD_RBC_RB_WPTR_CNTL", 0xf698), ("UVD_RBC_RB_CNTL", 0xf6a4), ("UVD_STATUS", 0xf6bc),
       ("UVD_CONTEXT_ID", 0xf6f4)]
print("-- registers, %s" % what)
for n, r in common + (own if uvd else []):
    print("%-30s %05x %08x" % (n, r, rd(r)))
v, d = rd(0x618), rd(0x610)
print("uvdclk (dividers, CG_VCLK_CNTL:CG_DCLK_CNTL bits 0-6): %d:%d (direct control bit 8: %d %d); CG_SCRATCH1's MHz: %d %d"
      % (v & 0x7f, d & 0x7f, v >> 8 & 1, d >> 8 & 1, rd(0x820) & 0xffff, rd(0x820) >> 16))
PY
}

echo "== idle"
regs idle 0
clip=${1:-}
if [ -n "$clip" ] && [ -f "$clip" ]; then
  echo "== decoding $clip through VA-API"
  if command -v vainfo >/dev/null 2>&1; then vainfo 2>&1 | head -n 30; fi
  if command -v ffmpeg >/dev/null 2>&1; then
    ( for i in 1 2 3 4 5 6; do ffmpeg -hide_banner -loglevel error -hwaccel vaapi -hwaccel_device /dev/dri/renderD128 \
        -i "$clip" -f null - ; done ) &
  elif command -v mpv >/dev/null 2>&1; then
    mpv --really-quiet --hwdec=vaapi --vo=null --loop-file=6 "$clip" &
  else
    echo "no ffmpeg nor mpv: install one (sudo apt install ffmpeg vainfo mesa-va-drivers)"
  fi
  dec=$!
  sleep 2
  for i in 1 2 3 4 5; do
    for f in /sys/kernel/debug/dri/*/radeon_pm_info; do [ -f "$f" ] && { echo "-- $f (decoding, $i)"; cat "$f"; }; done
    regs "decoding, sample $i" 1
    sleep 1
  done
  kill "$dec" 2>/dev/null; wait "$dec" 2>/dev/null
  dmesg 2>/dev/null | grep -iE 'uvd' | tail -n 20
fi
echo "== the video BIOS (ACPI's VFCT table, read only)"
here=$(dirname "$0")
if [ -r /sys/firmware/acpi/tables/VFCT ]; then
  cp /sys/firmware/acpi/tables/VFCT "$here/uvd-vbios.bin" 2>/dev/null || cat /sys/firmware/acpi/tables/VFCT > /tmp/uvd-vbios.bin
  ls -l "$here/uvd-vbios.bin" /tmp/uvd-vbios.bin 2>/dev/null
  md5sum /sys/firmware/acpi/tables/VFCT
else
  echo "no VFCT table (a BIOS's: the ROM at 0xC0000; not read here)"
fi
echo "== done"
