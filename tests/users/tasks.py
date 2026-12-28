#!/usr/bin/env python3
"""tasks.py: the files of an agent's task are in the home of who asks for it
(mynos-t6ra.14, doc/decisions/users.md): two users, each with an agentd of its own,
both at their task 1 at the same time. The model is tests/ipc/fakellm.
Lines "users: ... ok" or "FAIL". The machine: machine.py."""
from machine import *
llm = "LLM_DEFAULT=fake\nLLM_FAKE_API=anthropic\nLLM_FAKE_MODEL=fake-claude\nLLM_FAKE_KEY=k\nLLM_FAKE_URL=http://127.0.0.1:8090/v1\n"
m = Machine(disk({"etc/firstuser": "cesare\n", "etc/secrets/llm.env": llm, "etc/agent.env": "AGENT_TASKS=3\n",
                  "local/bin/fakellm.byte": Path("tests/ipc/fakellm.byte")}), 1)
twice(m, "user password", "New password:", "Again:", "cespass1"); m.wait("^Done", 20)
twice(m, "user add ale", "New password:", "Again:", "alepass1"); m.wait("^ale, 1001", 40)
m.type("user groups ale shared llm"); answers("ale", "alepass1")
# (ale guesses the name of the first user's task's /tmp, and is there first)
ssh("ale", "alepass1", "mkdir /tmp/task-1000-1; echo bait > /tmp/task-1000-1/bait")
m.keys("fakellm.byte 8090 1 &\\n"); m.wait("fakellm: listening", 20)
m.keys("agentd.byte &\\n"); m.wait("agentd: service agent", 20)
hers = subprocess.Popen(["ssh", *OPTS, "-tt", "-p", str(port), "ale@127.0.0.1", "agentd.byte"], env=env("alepass1"), stdin=subprocess.PIPE,
                        stdout=open(D + "/hers", "wb"), stderr=subprocess.STDOUT, start_new_session=True)
say("each starts an agent of its own", m.wait(r"(agentd: service agent[\s\S]*){2}", 40), m.said())

def task(who, other):
    here = "/home/%s/agents/task-1" % who
    return ("task.byte '[run_command] {\"command\": \"echo ran-by-%s > %s/ran.txt; echo tmp-of-%s > /tmp/t; cat /tmp/t; ls /home/%s; cat /home/%s/mine.txt /home/%s/mine.txt; echo out > /home/%s/out.txt\"}"
            " ;; [write_file] {\"path\": \"%s/wrote.txt\", \"content\": \"wrote-by-%s\"}'; echo end" % (who, here, who, other, who, other, who, here, who))
import threading
got = {}
def go(who, pw, other): got[who] = ssh(who, pw, task(who, other), 90)[1]
ts = [threading.Thread(target=go, args=a) for a in (("cesare", "cespass1", "ale"), ("ale", "alepass1", "cesare"))]
for t in ts: t.start()
for t in ts: t.join()
for who, pw, other in (("cesare", "cespass1", "ale"), ("ale", "alepass1", "cesare")):
    t = got[who]
    say("%s's task is carried out, with a /tmp of its own" % who, "task 1: done" in t and re.search(r"^(result: )?tmp-of-%s$" % who, t, re.M) and "tmp-of-" + other not in t, t)
    say("%s's sees neither home, but its own folder" % who, "cesare's own" not in t and "task 1: done" in t, t)
    c, t = ssh(who, pw, "cd agents/task-1; pwd; cat ran.txt wrote.txt; echo; echo more >> ran.txt; echo more >> wrote.txt; tail -n 1 ran.txt; ls ~; rm ran.txt; ls; echo end")
    say("its files are in /home/%s, and that user's to change" % who, "/home/%s/agents/task-1" % who in t and "ran-by-" + who in t and "wrote-by-" + who in t
        and re.search(r"^more$", t, re.M) and "out.txt" not in t and "ran.txt" not in t.split("agents")[-1] and "end" in t, t)
c, t = ssh("cesare", "cespass1", "cat /tmp/task-1000-1-2/t; echo end")
c, t2 = ssh("ale", "alepass1", "ls /tmp/task-1000-1; echo; cat /tmp/task-1000-1-2/t; echo x > /tmp/task-1000-1-2/x; echo end")
say("a folder that another user made first is not a task's /tmp", "tmp-of-cesare" in t and re.search(r"^bait$", t2, re.M) and not re.search(r"^t$", t2, re.M), t + t2)
say("nor is a task's /tmp another user's to read or write", "tmp-of-cesare" not in t2 and t2.count("denied") >= 2 and "end" in t2, t2)
c, t = ssh("ale", "alepass1", "ls /home/cesare/agents; cat /home/cesare/agents/task-1/wrote.txt; echo end")
say("nobody else's", "wrote-by" not in t and not re.search(r"^\S*task-1", t, re.M) and "end" in t, t)
try: os.killpg(hers.pid, signal.SIGKILL)
except ProcessLookupError: pass
hers.wait(); finish(m)
