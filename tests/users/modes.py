#!/usr/bin/env python3
"""modes.py: modes and owners enforced on an ext2 system disk (mynos-t6ra.5,
doc/decisions/users.md, step 5): the first user, an administrator; ale, who is
not; the system. Each may what the modes say, and the administrator as the
owner of what is the system's. On FAT it says that there is nothing to try.
Lines "users: ... ok" or "FAIL". The machine: machine.py; the program: modes.ml."""
from machine import *
if not ext2:
    print("users: FAT: modes: done, 0 failed (FAT keeps no modes: nothing to try)", flush=True); shutil.rmtree(D) if not os.environ.get("KEEPDIR") else None; sys.exit(0)

m = Machine(disk(), 8)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 40)
answers("ale", "alepass1"); answers("user", "cespass1")
A, U = ("ale", "alepass1"), ("user", "cespass1")
def do(who, *ops):
    c, t = ssh(*who, "ocamlrun /usr/local/bin/modes.byte " + " ".join("'%s'" % o for o in ops), 60)
    r = re.findall(r"^modes: (.*): ([^:\n]*)$", t, re.M); return [x[1] for x in r], t
def expect(what, who, *pairs):
    """pairs: OP, what it is to say; what differs is told"""
    got, t = do(who, *pairs[0::2]); want = list(pairs[1::2])
    say(what, got == want, "; ".join("%s: %s, not %s" % (o, g, w) for o, g, w in zip(pairs[0::2], got + ["nothing"] * 99, want) if g != w) + "\n" + t[-200:])
H, S = "/mnt/disk0/home", "/home/shared"

expect("a home is its user's alone, by its mode", U, "stat,%s/user" % H, "700 1000 1000", "ls,%s/ale" % H, "EACCES", "stat,%s/ale" % H, "700 1001 1001",
       "read,%s/ale/x" % H, "EACCES", "make,%s/ale/y,644" % H, "EACCES")
expect("a new file is its maker's, of the maker's group", A, "umask,022", "2", "make,/home/user/a,666", "ok", "stat,/home/user/a", "644 1001 1001", "umask,002", "22",
       "make,/home/user/b,666", "ok", "stat,/home/user/b", "664 1001 1001", "make,/home/user/c,600", "ok", "stat,/home/user/c", "600 1001 1001",
       "dir,/home/user/d,777", "ok", "stat,/home/user/d", "775 1001 1001")
expect("she opens her home: what the modes say is read, the rest not", A, "chmod,/home/user,711", "ok", "chmod,/home/user/a,644", "ok")
expect("  (the first user)", U, "ls,%s/ale" % H, "EACCES", "read,%s/ale/a" % H, "ok", "read,%s/ale/c" % H, "EACCES", "write,%s/ale/a" % H, "EACCES", "both,%s/ale/a" % H, "EACCES",
       "rm,%s/ale/a" % H, "EACCES", "make,%s/ale/z,644" % H, "EACCES", "chmod,%s/ale/a,666" % H, "EPERM", "chown,%s/ale/a,1000,1000" % H, "EPERM", "date,%s/ale/a,1000" % H, "EPERM",
       "touch,%s/ale/a" % H, "EACCES", "trunc,%s/ale/a" % H, "EACCES", "map,%s/ale/a" % H, "ok", "map,%s/ale/c" % H, "EACCES")
expect("the homes' folder is the system's alone, an administrator's neither", U, "mv,/mnt/disk0/home,/mnt/disk0/homes", "EACCES", "mv,%s/ale,%s/old" % (H, H), "EACCES", "rmdir,%s/ale" % H, "EACCES",
       "dir,%s/eve,755" % H, "EACCES", "chmod,%s,777" % H, "EPERM", "chmod,%s/ale,777" % H, "EPERM")
expect("  even with the disk's root open to all", U, "chmod,/mnt/disk0,777", "ok")
expect("  (ale)", A, "make,/mnt/disk0/hers,644", "ok", "mv,/mnt/disk0/home,/mnt/disk0/homes", "EACCES", "rm,/mnt/disk0/hers", "ok")
expect("  (and closed again)", U, "chmod,/mnt/disk0,755", "ok")
expect("her home is still as she opened it, after another login", A, "stat,/mnt/disk0/home/ale", "711 1001 1001")
expect("access answers as open does", U, "access,%s/ale/a,r" % H, "ok", "access,%s/ale/a,w" % H, "EACCES", "access,%s/ale/c,r" % H, "EACCES", "access,%s/ale/d,x" % H, "ok",
       "access,%s/ale/d,w" % H, "EACCES", "access,/etc/users,w", "ok", "access,/etc/users,x", "EACCES")
expect("a file to write and not to read; to read and not to write, its owner's too", A, "chmod,/home/user/b,222", "ok", "read,/home/user/b", "EACCES", "both,/home/user/b", "EACCES",
       "append,/home/user/b", "ok", "chmod,/home/user/b,444", "ok", "append,/home/user/b", "EACCES", "read,/home/user/b", "ok", "rm,/home/user/b", "ok")
expect("a folder without x is not passed, without r not listed, without w not changed", A, "make,/home/user/d/f,644", "ok", "chmod,/home/user/d,600", "ok", "read,/home/user/d/f", "EACCES",
       "ls,/home/user/d", "f", "chmod,/home/user/d,300", "ok", "ls,/home/user/d", "EACCES", "read,/home/user/d/f", "ok", "chmod,/home/user/d,500", "ok",
       "make,/home/user/d/g,644", "EACCES", "rm,/home/user/d/f", "EACCES", "mv,/home/user/d/f,/home/user/f", "EACCES", "dir,/home/user/d/e,755", "EACCES", "sym,x,/home/user/d/s", "EACCES",
       "ln,/home/user/a,/home/user/d/l", "EACCES", "chmod,/home/user/d,755", "ok", "mv,/home/user/d/f,/home/user/f", "ok")
expect("the system's files: she reads, and changes none", A, "read,/etc/users", "ok", "write,/etc/users", "EACCES", "make,/etc/hers,644", "EACCES", "make,/usr/local/bin/hers,755", "EACCES",
       "rm,/etc/services", "EACCES", "chmod,/etc/users,666", "EPERM", "make,/mnt/disk0/hers,644", "EACCES", "make,%s/hers,644" % H, "EACCES", "rmdir,%s/ale" % H, "EACCES", "mv,%s/ale,%s/me" % (H, H), "EACCES")
expect("an administrator changes them without sudo, as before; what is made there is the system's", U, "append,/etc/services", "ok", "make,/etc/new,644", "ok", "stat,/etc/new", "644 0 0",
       "dir,/usr/local/lib,755", "ok", "stat,/usr/local/lib", "755 0 0", "chmod,/etc/new,600", "ok", "read,/etc/new", "ok", "mv,/etc/new,/etc/newer", "ok", "rm,/etc/newer", "ok", "rmdir,/usr/local/lib", "ok")
expect("in the shared folder a new file is the group's, and changed by all", A, "stat,%s" % S, "2770 0 100", "make,%s/n,666" % S, "ok", "stat,%s/n" % S, "664 1001 100", "dir,%s/d,777" % S, "ok",
       "stat,%s/d" % S, "2775 1001 100")
expect("  (the first user)", U, "append,%s/n" % S, "ok", "make,%s/d/u,666" % S, "ok", "stat,%s/d/u" % S, "664 1000 100", "make,%s/mine,666" % S, "ok", "stat,%s/mine" % S, "664 1000 100")
expect("with the sticky bit each removes its own", A, "chmod,%s/d,3777" % S, "ok", "make,%s/d/h,666" % S, "ok", "rm,%s/d/u" % S, "ok", "make,%s/d/h2,666" % S, "ok")
expect("  (the first user)", U, "rm,%s/d/h" % S, "EPERM", "mv,%s/d/h,%s/d/k" % (S, S), "EPERM", "make,%s/d/v,666" % S, "ok", "mv,%s/d/v,%s/d/h2" % (S, S), "EPERM", "rm,%s/d/v" % S, "ok")
expect("a file is not given away; its group only to one of the owner's", A, "chown,/home/user/a,1000,-1", "EPERM", "chown,/home/user/a,-1,100", "ok", "stat,/home/user/a", "644 1001 100",
       "chown,/home/user/a,-1,10", "EPERM", "chown,/home/user/a,1001,1001", "ok", "chmod,/home/user/a,6755", "ok", "chown,/home/user/a,-1,100", "ok", "stat,/home/user/a", "755 1001 100")
say("the console's: the first user's things as ever", "hello" in m.type("echo hello > x.txt; cat x.txt; rm x.txt"))
expect("users and groups by name and number", A, "me", "1001 1001 1001 100", "user,ale", "ale 1001 1001 /home/user", "user,1000", "user 1000 1000 /home/user", "user,0", "root 0 0 /", "user,nobody", "nobody",
       "user,1077", "nobody", "group,shared", "shared 100 user ale", "group,1001", "ale 1001 ", "group,10", "admin 10 user", "group,none", "nobody")
expect("(a file for the others to write and not to read, mapped by its user)", A, "make,%s/w,666" % S, "ok", "chmod,%s/w,622" % S, "ok", "chown,%s/w,-1,1001" % S, "ok")
import threading; got = []; th = threading.Thread(target=lambda: got.append(do(A, "share,%s/w,%d" % (S, 14 * slow))[0])); th.start(); time.sleep(6 * slow)
expect("  another writes at its end, by the pager, and is given nothing of it", U, "wmap,%s/w" % S, "4 EACCES denied", "read,%s/w" % S, "EACCES")
th.join(); say("  which its user sees", got[0] == ["y 6"], repr(got))
expect("a folder without r is not opened, nor listed", A, "dir,/home/user/nr,300", "ok", "read,/home/user/nr", "EACCES", "chmod,/home/user/nr,700", "ok", "read,/home/user/nr", "ok", "rmdir,/home/user/nr", "ok")
expect("the date of a change is the change's, not that of its writing", A, "dates,/home/user/when", "true true true", "rm,/home/user/when", "ok")
# (a program that waits at a FIFO of /tmp stops nobody else there)
do(A, "fifo,/tmp/wait"); th = threading.Thread(target=lambda: ssh("ale", "alepass1", "ocamlrun /usr/local/bin/modes.byte read,/tmp/wait", 25)); th.start(); time.sleep(5 * slow)
expect("in /tmp a file is given to a group of one's own, not away", A, "make,/tmp/g,644", "ok", "chown,/tmp/g,-1,100", "ok", "stat,/tmp/g", "644 1001 100", "chown,/tmp/g,-1,10", "EPERM", "chown,/tmp/g,1000,-1", "EPERM", "rm,/tmp/g", "ok")
expect("/tmp answers while a program waits at a FIFO", U, "make,/tmp/other,644", "ok", "read,/tmp/other", "ok", "rm,/tmp/other", "ok"); do(A, "both,/tmp/wait"); th.join()
expect("a user does not become another by setuid", A, "become,1000,1000,1001", "EPERM", "become,0,0,1001", "EPERM", "me", "1001 1001 1001")
def as_system(*ops):
    m.keys("sudo ocamlrun /usr/local/bin/modes.byte " + " ".join(ops) + "\\n"); time.sleep(2 * slow); m.keys("cespass1\\n"); was = len(m.said()); time.sleep(6 * slow)
    return re.findall(r"^modes: (\S+): (.*)$", m.said(), re.M)[-len(ops):]
got = [x[1] for x in as_system("become,65534,65533,65532+65531", "me", "read,/etc/users", "write,/etc/users", "ls,%s/user" % H, "become,0,0,10")]
say("the system's program becomes any user, for good", got == ["ok", "65534 65534 65534 65533 65532 65531", "ok", "EACCES", "EACCES", "EPERM"], repr(got) + m.said()[-300:])
m.keys("shutdown\\n"); m.q.wait(60 * slow)
r = run("e2fsck", "-fn", D + "/disk.img"); say("the disk is in order", r.returncode == 0, r.stdout.decode()[-600:])
finish(m)
