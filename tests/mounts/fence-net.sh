# a fence and another machine's disk (mynos-ma7e), run confined by the
# suite (lane b): its docs bound on a yes; then fs/1 spoken to the proxy
# self/fatfs (or self/ext2: $1) directly: that folder only (ipcd reads the requests)
bind -r /net/self/disk/home/user/docs /home/user/proj/rdocs
/home/user/proj/fsdirect.byte self/$1 "home/user/docs/A long file name.txt"
/home/user/proj/fsdirect.byte self/$1 etc/ipc/hello.txt
echo fencenet-done
