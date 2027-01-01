# check-sound.sh SCRIPT=ports/wine/tests/wsstall.sh (mynos-m3mx.36):
# wineserver's answers timed (tests/wsstall.c), 75 s with the registry
# changed every 500 ms, then 75 s without a change; the native probe beside
# (tests/smp/lateness: the VM's own stalls told apart). Into s.txt.
export WINESERVER=/usr/local/bin/wineserver WINEDLLOVERRIDES='mscoree,mshtml='
W=/usr/local/bin/wine o=/home/user/s.txt
$W cmd /c echo prefix-made > $o 2>&1
[ ! -x /home/user/lateness ] || /home/user/lateness 10 30 300 2 > /home/user/late.txt &
echo "changed $(cat /proc/uptime 2>/dev/null)" >> $o
$W /home/user/wsstall.exe 75 30 500 >> $o 2>&1
echo "unchanged $(cat /proc/uptime 2>/dev/null)" >> $o
$W /home/user/wsstall.exe 75 30 0 >> $o 2>&1
ls -l /home/user/.wine/*.reg >> $o 2>&1
/usr/local/bin/wineserver -k
echo s-ended; echo s-ended >> $o
