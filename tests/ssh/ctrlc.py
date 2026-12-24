#!/usr/bin/env python3
"""Ctrl-C in a session of sshd's with a terminal (mynos-mirw), for
tools/pkg-ssh-test.sh.

  ctrlc.py SSH ARGS...     (the ssh command, with -tt and no command)

On MyNOS's disk: /home/user/own.ml, whose handler of SIGINT works a while and
exits 7; /home/user/deaf.ml, which ignores it. Types the next thing when the
last has been answered, never by the clock. Prints "ok WHAT" or "FAIL WHAT",
and what the session showed if anything failed.
"""
import re
import subprocess
import sys
import threading
import time

ssh = subprocess.Popen(sys.argv[1:], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT)
shown = b''
new = threading.Condition()


def receive():
    global shown
    while True:
        data = ssh.stdout.read1(4096)
        with new:
            if not data:
                new.notify_all()
                return
            shown += data
            new.notify_all()


reader = threading.Thread(target=receive, daemon=True)
reader.start()
at = 0        # what was shown before is not looked at again


def upto(pattern, seconds=60):
    """a line of the output that begins so, from the last one found on"""
    global at
    end = time.monotonic() + seconds
    regex = re.compile(rb'(?:^|[\r\n])(?:' + pattern.encode() + rb')')
    with new:
        while True:
            m = regex.search(shown, at)
            if m:
                at = m.end()
                return True
            left = end - time.monotonic()
            if left <= 0 or not reader.is_alive():
                return False
            new.wait(min(left, 0.5))


def send(text):
    try:
        ssh.stdin.write(text.encode())
        ssh.stdin.flush()
    except BrokenPipeError:
        pass


marks = 0


def ended(seconds=60):
    """the prompt is back: a mark of sh's, and the status of what ended"""
    global marks, at
    marks += 1
    before = at
    send('echo mark-%d-$?-\r' % marks)
    if not upto(r'mark-%d-[0-9]+-' % marks, seconds):
        return None
    return int(re.search(rb'mark-%d-([0-9]+)-' % marks, shown[before:]).group(1))


failed = False


def check(what, good):
    global failed
    failed = failed or not good
    print('ok' if good else 'FAIL', what, flush=True)


ended()
send('ocaml /home/user/own.ml\r')
good = upto('own-runs')
send('\x03')
good = upto('handler-began') and good
good = upto('handler-ended') and good
check('a handler of SIGINT ends its work', ended() == 7 and good)

send('ocaml /home/user/deaf.ml\r')
good = upto('deaf-runs')
send('\x03')
good = upto(r'\^C') and good
# it goes on: sh, which waits for it, does not take the next line
time.sleep(3)
send('echo too-$((40 + 2))\r')
good = not upto('too-42', 6) and good
send('\x03\x03')                       # the second at once
check('one that ignores it goes on, a second at once ends it', ended() == 137 and good)

send('ocaml\r')
good = upto('Enter #help')
send('while true do () done;;\r')
time.sleep(2)
send('\x03')
good = upto('Interrupted') and good
send('6 * 7;;\r')
good = upto('- : int = 42') and good
time.sleep(1.5)                         # (within a second, it would be the end)
send('\x03')                            # in its read
good = upto('Interrupted') and good
send('7 * 8;;\r')
good = upto('- : int = 56') and good
send('#quit;;\r')
# (sh back: the toplevel's read would take the next line too)
good = upto('(?:# )?mynos:') and good
check("the toplevel's phrase ends, then its read, and it stays", ended() == 0 and good)

so_far = len(shown)                     # (not the log)
send('log -f\r')
time.sleep(3)
send('\x03')
check('a program without a handler ends', ended() in (130, 137))

send('exit\r')
try:
    ssh.wait(20)
except subprocess.TimeoutExpired:
    ssh.kill()
if failed:
    for line in shown[:so_far].decode('utf-8', 'replace').replace('\r', '\n').split('\n'):
        if line.strip() and '\x1b[K' not in line:
            print('(shown)', line)
