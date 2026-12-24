# what the shell's commands and the package utils's say of links, dates and
# permissions, in the current directory; compared with programs.out
mkdir work
cd work
mkdir out in
echo precious > out/file
echo one > in/a
ln in/a in/b
ln -s ../out in/folder
ln -s ../out/file in/link
ln -s nowhere in/lost
touch -d '2001-02-03 04:05:06' in/a
touch -d @1200000000 out/file
chmod 750 in/a
chmod go-r,u+x out/file
touch -d 2010-10-10 in
echo "-- ls -l"
ls -l in | grep -v ' -> '
ls -l out/file
echo "-- the links"
ls -l in | grep ' -> ' | while read mode names size day hour rest; do echo "$mode $names $size $rest"; done
echo "-- through them"
cat in/link
ls in/folder
echo "-- stat"
stat in/a | grep -v inode
stat in/link | grep 'to '
stat -L in/link | grep changed
echo "-- find, du, tree, grep -r"
find in
find in -type l
find in -type d
tree in
grep -r precious in
grep precious in/link
echo "-- cp -r, and the copy goes"
cp -r in copy
stat copy/link | grep 'to '
echo changed > copy/a
cat in/a
cp -r in in/inside
rm copy/a copy/b copy/folder copy/link copy/lost
rmdir copy
ls out
echo "-- mv of a link, ln's refusals"
mv in/link moved
stat moved | grep 'to '
ln in/a in/b
ln in in2
ln -sf out in/lost
ls in/lost
touch -d yesterday x
rm in/a in/b in/folder in/lost
rmdir in
cat out/file
cd ..
echo "programs: ended"
