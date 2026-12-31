#!/bin/sh
# Recording, checked (mynos-o7p, doc/decisions/sound.md's 8): MyNOS in QEMU
# with a virtio sound card whose microphone is a PulseAudio server of the
# check's own (a null sink's monitor, in the test container: 440 Hz on the
# left, 660 on the right, at a real microphone's pace), recorded by
# record at two rates; the WAV files read back from the disk: their length,
# each channel's frequency, no gap. Then who records, a second program
# refused, and the microphone free again once its program has ended.
# Run in a built tree, in the test container:
#   podman run --rm -v TREE:/mynos:Z -w /mynos -e ARCH=x86_64 mynos-test tests/sound/record-check.sh
# Environment: ARCH (x86_64, aarch64), KEEP=1 (the files kept in tmp/record-check),
# RECORD_CARD=hda (a PC's HD Audio and a codec with a microphone, hda-micro:
# x86_64 only; mynos-y4eq)
set -eu
cd "$(dirname "$0")/../.."
d=$PWD/tmp/record-check; rm -rf "$d"; mkdir -p "$d"
qemu= mic= pulse=
trap 'kill $qemu $mic $pulse 2>/dev/null || true; [ -n "${KEEP:-}" ] || rm -rf "$d"' EXIT
python3 - "$d/tone.wav" <<'PY'
import math, struct, sys, wave
w = wave.open(sys.argv[1], "wb"); w.setnchannels(2); w.setsampwidth(2); w.setframerate(44100)
one = b"".join(struct.pack("<hh", int(12000 * math.sin(2 * math.pi * 440 * i / 44100)),
                           int(9000 * math.sin(2 * math.pi * 660 * i / 44100))) for i in range(44100))
w.writeframes(one * 240); w.close()
PY
export XDG_RUNTIME_DIR="$d" HOME="$d" PULSE_SERVER="unix:$d/pulse.sock" PULSE_SOURCE=mic.monitor PULSE_SINK=nowhere
pulseaudio -n --daemonize=no --exit-idle-time=-1 --use-pid-file=no --disallow-exit \
  -L "module-native-protocol-unix socket=$d/pulse.sock auth-anonymous=1" \
  -L "module-null-sink sink_name=mic rate=44100" -L "module-null-sink sink_name=nowhere rate=44100" > "$d/pulse.out" 2>&1 &
pulse=$!
i=0; while [ $i -lt 20 ] && ! pactl info >/dev/null 2>&1; do sleep 0.5; i=$((i + 1)); done
paplay --device=mic "$d/tone.wav" & mic=$!
if [ -n "${EXT2DISK:-}" ]; then tools/ext2-disk.py make "$d/disk.img" 64
else truncate -s 64M "$d/disk.img" && mkfs.fat -F 16 "$d/disk.img" >/dev/null && tools/disk-folders.sh "$d/disk.img"; fi
SOUND=alsa,in.dev=pulse,out.dev=pulse MIC=1 SOUNDCARD="${RECORD_CARD:-virtio}" VIRTIO=1 DISK="$d/disk.img" MEM=256 \
  tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
  -- -display none -serial null -serial "file:$d/log" -monitor "unix:$d/mon,server,nowait" > "$d/qemu.out" 2>&1 &
qemu=$!
waitfor() { i=0; while [ $i -lt "$2" ] && ! grep -aqF -- "$1" "$d/log" 2>/dev/null; do sleep 1; i=$((i + 1)); done; grep -aqF -- "$1" "$d/log"; }
# (a background command ends in "& :": run() adds "; M=...", and "&;" is
# not sh's, which says "unexpected ;" since 8d0f2aef)
run() { tools/type-keys.py "$d/mon" "$1; M=$2; echo mark-\$M:\\n"; waitfor "mark-$2:" "$3" || { echo "record-check: no end of: $1"; tail -20 "$d/log"; exit 1; }; }
waitfor 'mynos:/' 120 || { echo "record-check: no boot"; tail -5 "$d/log" "$d/qemu.out"; exit 1; }
# the host's side: whether QEMU's stream hears the microphone (with ALSA it
# does from the start, until the first recording ends)
paused() { [ "$(pactl list source-outputs | sed -n 's/.*Corked: //p')" = "$1" ] || { echo "record-check: the host's stream, paused: not $1 $2"; exit 1; }; }
run 'record -i' 1 60
t0=$(date +%s%N)
run 'record /home/user/a.wav 3' 2 90
t1=$(date +%s%N)
run 'record -r 16000 /home/user/b.wav 2' 3 90
run 'record /home/user/c.wav & :' 4 60
sleep 3
paused no "while one records"
run 'record -i' 5 60
run 'record /home/user/d.wav 1' 6 60
pid=$(grep -ao 'process [0-9]* records' "$d/log" | tail -1 | tr -dc 0-9)
run "kill $pid" 7 60
sleep 2
run 'record -i' 8 60
paused yes "once the recording has ended"
run 'record /home/user/e.wav 1' 9 60
# one stopped by Ctrl-C: its shell collects it at once (a pid long gone)
tools/type-keys.py "$d/mon" 'record /home/user/g.wav\n'
waitfor 'recording into /home/user/g.wav' 60 || { echo "record-check: no recording to interrupt"; exit 1; }
sleep 2; paused no "while the one to interrupt records"
tools/type-keys.py "$d/mon" '{ctrl-c}'
sleep 3; paused yes "after Ctrl-C"
run 'record /home/user/f.wav 4 & :' 10 60            # (while the card plays, too)
run 'play -t 880 1000; play -t 990 500' 11 60
waitfor '4.0 s in /home/user/f.wav' 20 || { echo "record-check: no recording while it plays"; exit 1; }
printf 'quit\n' | socat - "UNIX-CONNECT:$d/mon" >/dev/null || true
wait $qemu || true; qemu=
grep -a "^soundd\|^a microphone\|^no microphone\|^record:" "$d/log" | tr -d '\r' | sed 's/^/  /'
said() { grep -aqF -- "$1" "$d/log" || { echo "record-check: not said: $1"; exit 1; }; }
said "nobody records"; said "process $pid records"; said "record: process $pid is recording"
[ "$(grep -ac 'nobody records' "$d/log")" -eq 2 ] || { echo "record-check: the microphone not free once its program was killed"; exit 1; }
if grep -aq 'frames lost' "$d/log"; then echo "record-check: frames lost"; exit 1; fi
echo "  3 s recorded in $(((t1 - t0) / 1000000)) ms (the command typed and started, too)"
[ $((t1 - t0)) -ge 3000000000 ] || { echo "record-check: faster than the time it recorded"; exit 1; }
for f in a b c e f; do mcopy -n -i "$d/disk.img" "::/home/user/$f.wav" "$d/$f.wav" 2>/dev/null || echo "record-check: no $f.wav"; done
python3 - "$d" <<'PY'
import struct, sys, os
bad = 0
def wav(f):
    b = open(os.path.join(sys.argv[1], f), "rb").read()
    ch, rate = struct.unpack("<HI", b[22:28]); size = struct.unpack("<I", b[40:44])[0]
    s = struct.unpack("<%dh" % (size // 2), b[44:44 + size])
    return rate, s[0::2], s[1::2]
def hz(s, rate): return sum(1 for a, b in zip(s, s[1:]) if a < 0 <= b) * rate / len(s)
for f, want, secs in (("a.wav", 44100, 3), ("b.wav", 16000, 2), ("c.wav", 44100, None), ("e.wav", 44100, 1), ("f.wav", 44100, 4)):
    rate, l, r = wav(f)
    # a gap or a repeat: a step larger than the tone's own largest one
    import math
    step = max(abs(b - a) for a, b in zip(l, l[1:])); most = 12000 * 2 * math.pi * 440 / rate * 1.1
    ok = rate == want and (len(l) == rate * secs if secs else len(l) >= rate) and abs(hz(l, rate) - 440) < 3 and abs(hz(r, rate) - 660) < 3 and step <= most
    print("%s: %d Hz, %.2f s, left %.1f Hz, right %.1f Hz, largest step %d (at most %d): %s" % (f, rate, len(l) / rate, hz(l, rate), hz(r, rate), step, most, "ok" if ok else "BAD"))
    bad |= not ok
sys.exit(bad)
PY
echo "record-check: ok (${RECORD_CARD:-virtio})"
