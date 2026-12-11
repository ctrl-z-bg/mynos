#!/bin/sh
# tests/rtc/chrome/run.sh OUT ROLE [SRC]: a call between Ariadne in QEMU and a
# headless Chrome on this host (milestone 3, doc/decisions/webrtc.md).
#  ROLE: Ariadne's, offer or answer; Chrome takes the other.
#  DC=1: data channels too (call.html's ?dc). VIDEO=1: each sends its
#    camera's pictures too (?video: Chrome's fake one, Ariadne's testcam),
#    each shows the other's (Ariadne's window's screenshots a.png, e.png,
#    v.png).
#  SRC: mic (default): tests/sound/tonemic's 440 Hz, the permission allowed
#    by two clicks (Ariadne's host candidate then its address); osc: an
#    oscillator's 550 Hz through MediaStreamAudioDestinationNode, no
#    permission (the host candidate a .local name).
#  Chrome: a fresh profile in OUT, its fake microphone a 660 Hz tone, only
#  this page (no STUN server, its background networking off).
#  Out: OUT/log.txt, both pages' lines (what each hears, the packets,
#  Chrome's DTLS, SRTP, jitter and concealed samples); OUT/e.png, ps -t:
#  rtcd's and mediad's threads' processor time, 10 s apart.
#  Needs: tools/build-x86_64.sh's build, build/sweep/base-disk.img,
#  google-chrome, mtools, KVM. PORT: the test server's (8772); CHROME_FLAGS:
#  Chrome's more (--enable-webrtc-srtp-aes-gcm: SRTP's AES-GCM, as Meet's).
[ $# -ge 2 ] || { sed -n '2,20p' "$0"; exit 2; }
H=$(cd "$(dirname "$0")" && pwd); M=$(cd "$H/../../.." && pwd); T=$M/build/x86_64/tree
O=$(mkdir -p "$1" && cd "$1" && pwd); R=$2; SRC=${3:-mic}; P=${PORT:-8772}; N=25
[ $R = offer ] && CR=answer || CR=offer
python3 -c "
import wave,struct,math
w=wave.open('$O/tone660.wav','wb'); w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
w.writeframes(b''.join(struct.pack('<h',int(12000*math.sin(2*math.pi*660*i/48000))) for i in range(480000)))"
cp --sparse=always $M/build/sweep/base-disk.img $O/d.img
mmd -i $O/d.img ::/local/bin ::/local/pkg ::/local/pkg/services ::/local/pkg/tonemic 2>/dev/null
mcopy -o -i $O/d.img $T/ariadne/ariadne.byte ::/local/bin/ariadne.byte
mcopy -o -i $O/d.img $T/tests/sound/tonemic ::/local/pkg/tonemic/tonemic
printf 'start /usr/local/pkg/tonemic/tonemic\n' > $O/tonemic.rc; mcopy -o -i $O/d.img $O/tonemic.rc ::/local/pkg/services/tonemic.rc
if [ -n "$VIDEO" ]; then        # (Ariadne's camera: testcam's pattern)
  mmd -i $O/d.img ::/local/pkg/testcam 2>/dev/null
  mcopy -o -i $O/d.img $T/tests/camera/testcam ::/local/pkg/testcam/testcam
  printf 'start /usr/local/pkg/testcam/testcam\n' > $O/testcam.rc; mcopy -o -i $O/d.img $O/testcam.rc ::/local/pkg/services/testcam.rc
fi
: > $O/log.txt; python3 $H/serve.py $P $O/log.txt & SP=$!
export DRIVE_ARCH=x86_64 KVM=1 VIRTIO=1 SOUNDCARD=sb16 SOUND=wav:$O/out.wav MEM=1536 DISK=$O/d.img; D=$M/ariadne/wpt/drive.py
python3 $D boot $T $O > $O/boot.txt 2>&1 || { tail -2 $O/boot.txt; kill $SP; exit 1; }
RP=$(grep -a "started rtcd (pid" $O/log | sed "s/.*pid \([0-9]*\).*/\1/"); MP=$(grep -a "started mediad" $O/log | sed "s/.*pid \([0-9]*\).*/\1/")
mkdir -p $O/chrome
google-chrome --headless=new --user-data-dir=$O/chrome --no-first-run --no-default-browser-check \
  --disable-background-networking --disable-component-update --disable-sync --disable-default-apps --disable-extensions \
  --disable-domain-reliability --disable-client-side-phishing-detection --metrics-recording-only --no-pings \
  --disable-features=WebRtcHideLocalIpsWithMdns,OptimizationHints,MediaRouter,Translate \
  --use-fake-ui-for-media-stream --use-fake-device-for-media-stream --use-file-for-fake-audio-capture=$O/tone660.wav \
  --autoplay-policy=no-user-gesture-required --enable-logging=stderr $CHROME_FLAGS \
  "http://localhost:$P/call?me=chrome&role=$CR&n=$N&auto${DC:+&dc}${VIDEO:+&video}" > $O/chrome.log 2>&1 & CP=$!
U="http://10.0.2.2:$P/call?me=ariadne&role=$R&n=$N${DC:+&dc}${VIDEO:+&video}"
if [ $SRC = osc ]; then START="sleep:20"; U="$U&src=osc&auto"; else START="click:174,231 sleep:3 click:886,753 sleep:5"; fi
python3 $D do $T $O "keys:ARIADNE_AUTOPLAY=1 ARIADNE_TRUSTWORTHY=http://10.0.2.2:$P ariadne '$U' &\n" sleep:15 shot:a $START \
  click:110,300 sleep:1 "keys:ps -t $RP\nps -t $MP\n" sleep:10 "keys:ps -t $RP\nps -t $MP\n" sleep:2 shot:e sleep:5 shot:v sleep:7 quit > /dev/null 2>&1
kill $CP $SP; rm -f $O/d.img
grep -a "rtcd\|tonemic\|killed\|xception" $O/log | head -6
grep "hears\|stats:\|error\|closed\|^\S* *video\|camera" $O/log.txt | cut -c1-240
