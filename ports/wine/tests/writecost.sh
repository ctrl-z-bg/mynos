# check-sound.sh SCRIPT=ports/wine/tests/writecost.sh (mynos-m3mx.36): what
# a file write costs (tests/writecost.c), on /home (ext2) and in /tmp, twice
# each. Into s.txt.
export WINESERVER=/usr/local/bin/wineserver WINEDLLOVERRIDES='mscoree,mshtml='
W=/usr/local/bin/wine o=/home/user/s.txt
$W cmd /c echo prefix-made > $o 2>&1
for t in 1 2; do
    echo "home $t" >> $o; $W /home/user/writecost.exe 'Z:\home\user\wc.bin' 3 >> $o 2>&1
    echo "tmp $t" >> $o; $W /home/user/writecost.exe 'Z:\tmp\wc.bin' 3 >> $o 2>&1
done
/usr/local/bin/wineserver -k
echo s-ended; echo s-ended >> $o
