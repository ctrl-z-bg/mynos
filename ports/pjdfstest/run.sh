#!/bin/sh
# In MyNOX: pjdfstest's tests in a folder of the file system given:
#   run.sh DIR FS [OUT]      e.g. run.sh /home/user/pjd-work EXT2
# a line per test file on the console ("pjd: FS FILE ok N not-ok M"), the
# lines that failed in OUT.
here=$(cd "$(dirname "$0")" && pwd); dir=$1; fs=$2; out=${3:-/home/user/pjd-$fs.txt}
export PJDFS_FS=$fs
mkdir -p $dir; : > $out
tok=0; tbad=0
for t in $(cd $here/tests && ls */*.t | sort); do
  rm -rf $dir/w; mkdir $dir/w
  r=$(cd $dir/w && timeout ${LIMIT:-300} sh $here/tests/$t 2>&1)
  ok=$(echo "$r" | grep -c '^ok '); bad=$(echo "$r" | grep -c '^not ok ')
  echo "$r" | grep '^not ok ' | sed "s|^|$t: |" >> $out
  echo "pjd: $fs $t ok $ok not-ok $bad"
  tok=$((tok + ok)); tbad=$((tbad + bad))
done
rm -rf $dir/w; sync
echo "pjd-summary: $fs ok $tok not-ok $tbad"
