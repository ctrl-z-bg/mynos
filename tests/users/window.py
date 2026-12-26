#!/usr/bin/env python3
"""window.py: su in a window of the desktop (mynos-t6ra.7, doc/decisions/users.md):
the other user's shell in a terminal that the system holds, su carrying keys
and text; its keys and its text no other user's program reads or writes; the
window's size; Ctrl-C; the command's status; the window closed.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *

m = Machine(disk({"home/user/ask.ml": "let () = List.iter (fun n -> let r = match Console.call (Console.connect ~service:n ()) (Console.Write \"spy\") with () -> \"written\" | exception Ipc.Remote_error (_, e) -> e | exception Mynos.Error (_, c) -> Mynos.error_name c in Printf.printf \"%s: %s\\n\" n r) [ \"pts0\"; \"pts1\" ]\n"}), 14)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40)
twice(m, "user add eve", "New password:", "Again:", "evepass1"); m.wait("^eve, 1002", 40)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 40)
answers("ale", "alepass1"); answers("user", "cespass1"); answers("eve", "evepass1")
m.keys("gui\\n"); time.sleep(16 * slow)
# (a terminal at the front: what is typed goes there, and is seen by files)
ssh("user", "cespass1", "ocamlrun /bin/terminal.byte > /dev/null 2>&1 & sleep 5")
def of_user(f): return ssh("user", "cespass1", "cat " + f)[1]
def of_ale(f): return ssh("ale", "alepass1", "cat " + f)[1]
def type_(s, w=2): m.keys(s + "\\n"); time.sleep(w * slow)
type_("echo here > w.txt"); say("(the window has the keys)", "here" in of_user("w.txt"), of_user("w.txt"))
type_("su ale", 3); type_("wrong", 4); type_("cat /proc/self/status > w1.txt")
say("a wrong password: still the first user", re.search(r"^Uid:\s1000", of_user("w1.txt"), re.M), of_user("w1.txt"))
type_("su ale", 3); type_("alepass1", 6); type_("cat /proc/self/status > a1.txt; pwd >> a1.txt")
t = of_ale("a1.txt"); say("su in the window: ale, in ale's home", re.search(r"^Uid:\s1001", t, re.M) and "/home/user" in t and "a1.txt" not in ssh("user", "cespass1", "ls")[1], t + m.said()[-500:])
c, t = ssh("user", "cespass1", "ps"); say("the terminal is the system's; the window the first user's", "login" in t and re.search(r"\bsu\b", t), t)
c, t = ssh("eve", "evepass1", "cat > ask.ml", stdin=None, input=open(D + "/root/home/user/ask.ml", "rb").read()); c, t = ssh("eve", "evepass1", "ocaml ask.ml")
c, t2 = ssh("user", "cespass1", "ocaml ask.ml")
say("another user's programs do not write there, nor the first's", "written" not in t + t2 and ("denied" in t and "denied" in t2), t + t2)
type_("stty size > a2.txt || echo none > a2.txt"); type_("sleep 100", 1); m.keys("{ctrl-c}"); time.sleep(slow); type_("echo after > a3.txt")
say("Ctrl-C ends what runs there, not su", "after" in of_ale("a3.txt"), of_ale("a3.txt"))
type_("su eve", 3); type_("evepass1", 6); type_("cat /proc/self/status > e1.txt; echo typed > e2.txt")
t = ssh("eve", "evepass1", "cat e1.txt e2.txt")[1]; say("su inside su: eve, at the same terminal", re.search(r"^Uid:\s1002", t, re.M) and "typed" in t, t)
type_("exit", 3); type_("cat /proc/self/status > a5.txt"); say("exit: ale again", re.search(r"^Uid:\s1001", of_ale("a5.txt"), re.M), of_ale("a5.txt"))
type_("sudo cat /proc/self/status > a6.txt", 3); type_("alepass1", 5); say("sudo there: ale is no administrator", "Uid" not in of_ale("a6.txt"), of_ale("a6.txt"))
type_("su user", 3); type_("cespass1", 6); type_("sudo cat /proc/self/status > w4.txt", 3); type_("cespass1", 6)
say("the first user inside ale's: sudo has the terminal, and is the system", re.search(r"^Uid:\s0", of_user("w4.txt"), re.M), of_user("w4.txt"))
type_("exit", 3)
type_("exit", 3); type_("cat /proc/self/status > w2.txt")
say("exit: the first user's shell again", re.search(r"^Uid:\s1000", of_user("w2.txt"), re.M), of_user("w2.txt"))
type_("sudo cat /proc/self/status > w5.txt", 3); type_("cespass1", 6)
say("sudo in the window itself", re.search(r"^Uid:\s0", of_user("w5.txt"), re.M), of_user("w5.txt"))
type_("su ale -c 'exit 7'; echo status $? > w3.txt", 3); type_("alepass1", 6)
say("a command, and its status", "status 7" in of_user("w3.txt"), of_user("w3.txt"))
type_("su ale", 3); type_("alepass1", 6); type_("sleep 200 & echo on > a4.txt")
on = "on" in of_ale("a4.txt")
c, t = ssh("user", "cespass1", "ps"); pid = re.findall(r"^ *(\d+) .* terminal", t, re.M); ssh("user", "cespass1", "kill " + (pid or ["0"])[0]); time.sleep(4 * slow)
c, t2 = ssh("user", "cespass1", "ps")
say("the window closed: ale's session there ends", on and pid and not re.search(r"\blogin\b|\bsu\b", t2), t + "|" + t2)
# (the system made to speak at somebody else's port: with her password, and ale's own command)
SH = "ocamlrun /usr/local/bin/share.byte "
got = []; import threading; th = threading.Thread(target=lambda: got.append(ssh("ale", "alepass1", SH + "hear %d" % (25 * slow), 60)[1])); th.start(); time.sleep(4 * slow)
c, t = ssh("ale", "alepass1", SH + "terminal ale alepass1 ear"); c, t2 = ssh("ale", "alepass1", SH + "terminal ale alepass1 clipboard"); th.join()
c, ps = ssh("user", "cespass1", "ps"); time.sleep(10 * slow); c, ps2 = ssh("user", "cespass1", "ps")
say("the system's terminal says nothing at a port that is not of who asked", "started" in t and "started" in t2 and "heard: " in got[0] and "spoken" not in got[0] and '"' not in got[0], t + t2 + got[0])
say("and it ends", not re.search(r"\blogin\b", ps2) and "clipboard" in ps2, ps2)
finish(m)
