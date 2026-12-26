# 12. Language Models and Agents

MyNOS can ask a language model: a question (`llm`), a command for the
shell (`ask`), or a whole task, carried out step by step with the
system's own tools (`agent`, and the Agent window). The models are not
in MyNOS: they are services on the Internet (Claude, OpenAI) or programs
on your computer (Ollama, vLLM), reached through the network. In MyNOS
they are one more service, `llmd`, which programs ask over typed IPC
like any other. This chapter shows how to configure it (12.1–12.2), the
three commands (12.3–12.5), what the agent may do and how it asks you
first (12.6–12.8), how to see what it did (12.9), and agents of several
machines working together, watching them and comparing their ways
(12.10–12.13). How it is built is told in
chapter 21.

Everything here is **optional**. Without a configuration MyNOS works the
same; `llm`, `ask` and the agent say that no model is configured.

## 12.1 What you need

- A network (chapter 9): MyNOS reaches the model through `netd`.
- An account with a provider and its API key, or a model server on your
  computer that speaks OpenAI's Chat Completions (Ollama, vLLM,
  llama.cpp, LM Studio...).
- A file `/etc/secrets/llm.env` describing the models: the **profiles**.

## 12.2 Step 1: the configuration file

`llmd` reads `/etc/secrets/llm.env`, a `.env` file like those of many
programs: one `NAME=value` per line. It reads it again **at every
request**, so an edit takes effect at once, with no restart.

The easiest way to make it is on your computer. In MyNOS's sources,
copy `llm.env.example` to `llm.env`, put your keys in it, and start
MyNOS with `tools/run-demo.sh`, which copies it into the disk image:

```
run-demo.sh: llm.env copied to /etc/secrets/llm.env
```

(`llm.env` is ignored by git: your keys stay out of the repository.)
You can also write the file inside MyNOS with `edit /etc/secrets/llm.env`, or
bring it in with `fetch -o` (chapter 9).

**Profiles.** Each model you want to use is a profile, a group of lines
`LLM_<NAME>_...`. Programs choose a profile by its name in lower case
(`llm -p local ...`), or get the default one.

| Line | Meaning |
|---|---|
| `LLM_DEFAULT=name` | the profile used when none is chosen; without it, the first one in the file |
| `LLM_<NAME>_API` | `anthropic` (Claude's Messages API) or `openai` (Chat Completions) |
| `LLM_<NAME>_MODEL` | the model's name for that API |
| `LLM_<NAME>_KEY` | the API key; empty for servers that need none |
| `LLM_<NAME>_URL` | the API's address, ending in `/v1`; by default Anthropic's or OpenAI's |
| `LLM_<NAME>_MAX_TOKENS` | the longest answer, in tokens (16000 by default) |
| `LLM_<NAME>_EFFORT` | `anthropic` only: `low`, `medium`, `high`, `xhigh` or `max`, how much the model thinks |
| `LLM_<NAME>_FALLBACKS` | `anthropic` only: `default` lets the API answer with another model when this one declines |
| `LLM_<NAME>_IMAGES` | `yes` or `no`: the model takes pictures (by default `yes` for `anthropic`, `no` for `openai`) |
| `LLM_<NAME>_TOOLS` | `yes` or `no`: the model calls tools (`yes` by default) |
| `LLM_<NAME>_CONTEXT` | its context window, in tokens (for programs that ask; not said by default) |
| `LLM_<NAME>_PRICE_IN`, `_PRICE_OUT` | the price of a million tokens in and out, in a currency of your choice (for programs that count costs) |
| `LLM_<NAME>_PRICE_CACHE_READ`, `_PRICE_CACHE_WRITE` | the price of a million tokens in read from the provider's cache, and written to it (by default `_PRICE_IN`). `llmd` asks Anthropic's API to cache the prompt so far, for the next request of a conversation (a five-minute entry); for Claude Opus 5.6, for example, `4`, `20`, `0.2` and `5` dollars |
| `LLM_<NAME>_DAY_TOKENS` | the most tokens (in and out) the profile may use a day, UTC; then its requests are refused (no limit by default) |
| `LLM_<NAME>_DAY_COST` | the most it may cost a day, from its prices |
| `LLM_DAY_COST` | the most all the profiles together may cost a day |
| `LLM_<NAME>_REMOTE_DAY_COST` | the most each other machine may spend of this profile a day, when it calls through the IPC bridge (9.10); its use is shown apart, `PROFILE@MACHINE`, by `llm -u` |

`llm -u` shows what each profile used today and its limits. llmd counts
in `/home/user/llm.usage`, so a restart does not reset the day; an answer
that starts below a limit may end a little above it.

`API` and `MODEL` are required; a profile without them makes every
request fail with a message naming the line that is wrong.

The syntax is a `.env` file's: `#` starts a comment; `export ` before a
line is allowed; a value may be in double quotes, in single quotes, or
bare (a ` #` then ends it); `${NAME}`, in a bare or double-quoted value,
is replaced by a value set earlier in the file, so that one key can
serve several profiles.

A file with two profiles, Claude by default and a model on your
computer (the key is a placeholder: never write a real key in a
document, or in a file others can read):

```
LLM_DEFAULT=claude

ANTHROPIC_API_KEY=sk-ant-...
LLM_CLAUDE_API=anthropic
LLM_CLAUDE_MODEL=claude-opus-5-6
LLM_CLAUDE_KEY=${ANTHROPIC_API_KEY}
LLM_CLAUDE_EFFORT=medium

# Ollama on your computer (10.0.2.2, seen from MyNOS)
LLM_LOCAL_API=openai
LLM_LOCAL_MODEL=qwen3:8b
LLM_LOCAL_URL=http://10.0.2.2:11434/v1
```

**Your keys.** `llmd` reads `/etc/secrets/llm.env`, and an administrator's
shell; no other user's program does (6.14) (`httpd` does not serve it, chapter 9). To keep a key out of MyNOS altogether, run on your
computer a proxy that adds it, point `URL` at it
(`http://10.0.2.2:PORT/v1`) and leave `KEY` empty.

## 12.3 Step 2: a question — `llm`

```
llm [-p PROFILE] [-s SYSTEM] [-v] QUESTION...
llm -l
llm -u
```

**List the profiles** first, to check the file:

```
mynos:/home/user$ llm -l
claude (default)	anthropic	claude-opus-5-6
local	openai	qwen3:8b
```

**Ask.** The words after the options are the question; quotes are not
needed. The answer is printed as it comes back, whole (it is not shown
while it is being written):

```
mynos:/home/user$ llm Which year was OCaml born?
```

| Option | What it does |
|---|---|
| `-p PROFILE` | use another profile |
| `-s SYSTEM` | a system prompt: instructions for the model. One word: quote it (`-s 'Be brief.'`) |
| `-v` | also print the model's name and the tokens used (`llm: MODEL, N tokens in, M out`) |
| `-l` | list the profiles: name, API, model |

Without a question, `llm` reads it from its input: `llm < question.txt`.
If the answer was cut at the profile's `MAX_TOKENS`, or the model
declined, `llm` says so after it.

Errors say what went wrong: `llm: no model configured: write
/etc/secrets/llm.env (see llm.env.example in MyNOS's sources)`; `llm: no
profile "gpt" (there are: claude, local)`; the provider's own message
for a bad key; `llm: no llm service (llmd)` if the service is not
running.

## 12.4 Step 3: a command for the shell — `ask`

`ask` is built into `sh`. Write what you want in your own words; the
model proposes **one command line**, with a sentence explaining it, and
`sh` runs it only if you say yes:

```
mynos:/home/user$ ask list the files in /home/user with their sizes
Lists the files in /home/user with their sizes.
  ls -l /home/user
Run it? [y/N]
```

Press `y` to run it; any other key (Enter included) does not, and the
status is then 1. The model is told how `sh` works (its syntax, and what
it lacks: what only bash has), every command available, the current
directory and its files. A question that needs no command gets a short
answer in words instead. `ask -p PROFILE ...` chooses the profile.

Nothing runs without your yes, in a script either. When `sh`'s input is
a file, the answer is read as a line from it.

## 12.5 Step 4: a task — `agent`

```
agent [-p PROFILE] [-s SERVICE,...] [-y] [-n TURNS] [-b TOKENS] [-c COST] [-a APPROVALS] [-d] [-t FILE] TASK...
```

`agent TASK` gives the task to the model **with tools**: it can look at
files, run commands, write and compile OCaml programs, and call MyNOS's
services. The model decides what to do; the agent does it, sends back
the result, and asks the model again, until the model answers without
asking for a tool.

```
mynos:/home/user$ agent Write the IP address of MyNOS in /home/user/ip.txt
agent: Write the IP address of MyNOS in /home/user/ip.txt
  net_config {}
  -> {"mac":"52:54:00:12:34:56","address":"10.0.2.15",...
  write /home/user/ip.txt (10 bytes)
  Do it? [y/N/a] y
  -> 10 bytes written to /home/user/ip.txt
I wrote 10.0.2.15 in /home/user/ip.txt.
agent: recording in /tmp/agent.trc (trace calls /tmp/agent.trc)
agent: 4211 tokens in, 187 out
```

(An illustration: what a model chooses to do varies.) Each line has a
meaning: `agent:` lines are the agent's own; indented lines are what a
tool does, and `->` its result (the first line, cut at 100 characters);
unindented lines are the model's words.

| Option | What it does |
|---|---|
| `-p PROFILE` | another profile |
| `-s SERVICE,...` | the typed services whose requests it may use (`net` by default; 12.7) |
| `-y` | no confirmations: everything is allowed. Careful |
| `-n TURNS` | at most so many calls to the model (20 by default) |
| `-b TOKENS` | a budget for the task: once its model calls have used so many tokens (in and out), it stops, the tools of the last answer not run |
| `-c COST` | the same in money, from the profile's prices (`LLM_<NAME>_PRICE_IN`, `_PRICE_OUT`: without them, refused) |
| `-a APPROVALS` | its questions go to an approvals service, answered with `approve` (12.6) |
| `-d` | it may hand work to other agents: tools `peers` and `delegate` (12.10) |
| `-t FILE` | where to save the recording (`/tmp/agent.trc` by default; 12.9) |
| `-C` | no task: what every model call would carry before the conversation, in bytes (the system prompt, each tool), and about how many tokens |

## 12.6 Confirmations

What only reads (a file, a directory, a module's signature, a request
marked safe) the agent does at once, and shows. What **changes things**
it shows first, and waits:

```
  run: ls /home/user
  Do it? [y/N/a]
```

| Key | Answer |
|---|---|
| `y` | yes, this once |
| `n`, Enter, anything else | no: the model is told you refused, and goes on without it |
| `a` | yes, and to everything else in this task |

What is confirmed: a command line (`run:`), a file written (`write PATH
(N bytes)`), an OCaml program run or built, and a service's request not
marked safe (`net_connect ...`). `-y` answers yes to all of them. The
agent runs with no privilege: it can do what your own commands can, no
more.

![Figure 12-1. The agent asks before it writes a file](../screenshots/agent-confirm.png)

*Figure 12-1. The agent asks before it writes a file.*


**From elsewhere.** The questions can wait at a service, approvalsd
(started by `init`), instead of the console, and be answered from another
terminal, a window, a phone, or another machine:

```
mynos:/home/user$ agent -a approvals Delete /home/user/old.txt
```

and, in another terminal (or on the PC, with `approve -s pc/approvals`
once the Pi's service is imported through the IPC bridge, chapter 9):

```
mynos:/home/user$ approve
1	agent (pid 31)	run: rm /home/user/old.txt
	task: Delete /home/user/old.txt
mynos:/home/user$ approve 1 y but keep a copy in /tmp
```

The words after the answer are **a note**: it goes to the model with the
tool's result, so that a person steers the agent without stopping it
("yes, but keep a copy", "no: write it in /tmp instead"). `approve -w`
shows each question as it comes and reads a line: `y`, `n` or `a`, and a
note after it. A question whose agent has ended goes away by itself.

Only a person answers. approvalsd takes an answer from `approve`, the
Approvals window, `httpd`'s page and the Telegram bot, started by `init`, by
a shell of yours (the console's, a terminal window's, ssh's) or by the
session; not if an agent, or any other program, is among those that started
it: an agent that runs `approve 1 y` is refused, and the question waits on.
This stops a program that says yes to itself, not one that has changed your
own files (a script your shell reads) or that types in your windows.

- **The Approvals window** (`approvals.byte`, from a terminal of the
  graphical session; `approvals.byte pc/approvals` for another machine's):
  the questions with Allow, Deny and Allow the task, and a field for the
  note.
- **The agent window** puts its questions at approvalsd too: its own
  buttons answer them, or any of these places, whichever comes first.
- **A page** of `httpd`, `/approvals`, for a phone or another computer:
  the same list and buttons, a field for the note. It is off until
  `/etc/secrets/approvals.key` holds a key of 12 characters or more; the page
  asks for it once and keeps it in a cookie. Whoever has the key can say
  yes to an agent: use it over WireGuard, an SSH tunnel, or a network you
  trust (it is plain HTTP).
- **Telegram**: `telegramd`, started by `init`, sends the questions to a
  phone, with the same three buttons; a message `y`, `n` or `a` and a
  note answers with the note (a reply to the question's message, when
  more than one waits). `/status`, `/pending`, `/help`; `/tasks`, the
  tasks of this machine's agentd, and `/stop`, stop them all, here and on
  the other machines (12.10). Set up once:

  1. In Telegram, **@BotFather**: `/newbot`, a name, a username ending in
     `bot`. It gives a token.
  2. Write it in `/etc/secrets/telegram.env` (`TELEGRAM_TOKEN=...`; on the host,
     `telegram.env` beside `llm.env`, which `tools/run-demo.sh` copies;
     `telegram.env.example` is the reference).
  3. Start MyNOS (or `telegramd.byte &`): the log (`log`) and
     `/home/user/telegram.code` show a code of six digits. Write `/start CODE`
     to the bot. From then on it answers that chat only, and has written
     it in `/etc/secrets/telegram.env`.

  Any program can write to the phone too: `telegramd.byte send TEXT`, or
  the service `telegram` (protocol telegram/1). Telegram's servers see the
  messages: who asks, the task, the action. Only HTTPS goes out (long
  polling): no port is opened.
## 12.7 What the agent can use

**Its own tools:**

| Tool | What it does | Asks first |
|---|---|---|
| `run_command` | one line of `sh`, in a new shell; its output and exit status come back | yes |
| `read_file` | a file's contents; a picture (PNG, JPEG, GIF, WebP) as the picture itself, for a model that sees | no |
| `screenshot` | the graphical session's screen as a picture (only for a model that sees) | no |
| `write_file` | writes (or replaces) a file | yes |
| `list_directory` | a directory's entries, with sizes | no |
| `ocaml_signature` | a module's interface, as the toplevel shows it (`Net`, `Gui`, `List`...) | no |
| `run_ocaml` | compiles an OCaml program against MyNOS's libraries (with `Unix`, `Thread`, `Str`, `Num`, `Graphics` when it names them, as `compile` does: 8.8); if it type-checks, runs it | yes, before running |
| `build_ocaml` | compiles a program into a `.byte` file, without running it (a window, a service) | yes |

Each `run_command` starts a new `sh`: a `cd` does not carry over to the
next one. A model sees pictures if its profile says so
(`LLM_<NAME>_IMAGES`, 12.2; Claude's models do by default): then
`read_file` gives it a photo or a screenshot itself, made smaller if it is
larger than 1568 pixels on a side, and `screenshot` lets it look at what
a window it started shows. For another model, a picture is a line saying
what it is. A program that keeps running (a window, a service) is built
with `build_ocaml` and started with `run_command "PROGRAM &"`.

**The packages' tools.** An installed package can add a tool of its own
(chapter 9, 9.8): `wiki` gives `wikipedia`, the beginning of an article;
`calc` gives `calculate`, exact arithmetic. Both change nothing, so the
agent uses them without asking.

**The services' requests.** With `-s`, every request of the services
named becomes a tool, called `SERVICE_REQUEST` (`net_resolve`,
`llm_chat`...), built from the service's own description of its protocol
(chapter 17). The typed services, by their registered names:

| Name | What it is | Its requests |
|---|---|---|
| `net` | the network (default) | `config`, `ping`, `resolve` (safe); `connect`, `listen`, `send`, `connect_tls`, UDP... |
| `llm` | the language models | `profiles` (safe), `chat` |
| `fatfs`, `tmpfs`, `memrofs` | the file services of `/home/user`, `/tmp`, `/` | `read`, `list`, `seek`, `close` (safe); `open`, `write`, `remove`, `mkdir`... |
| `ata0` | the disk driver | `info`, `read` (safe); `write` |
| `display` | the display server | `info` (safe); windows |
| `registry` | the names | `list`... |
| `console` | the console | modes, writing |
| `power` | `init`'s power service | `shutdown`, `reboot` |
| `clipboard`, `sound`, `pager` | the clipboard, sound, the external pager | ... |

For example, `agent -s net,registry 'Which services are running?'` lets
the model call `registry_list`. Give only what the task needs: a
request that is not marked safe still asks you first, but `-s power`
lets the model propose to turn the machine off.

> **THE MyNOS FACTOR — The type checker as a contract between the model
> and the system.**
> When the agent writes a program, it does not run what the model wrote
> and hope. `run_ocaml` first compiles it inside MyNOS, against the
> real interfaces of MyNOS's libraries. If the model got a type wrong,
> the compiler's message goes back to it, and nothing runs:
>
> ```
>   compile (1 lines of OCaml)
>   -> error: It does not compile: ...
> File "/tmp/.agent-35-1.ml", line 1, characters 23-25:
> 1 | let () = print_endline 42
>                            ^^
> Error: The constant 42 has type int but an expression was expected of type
>          string
> ```
>
> Only a program that type-checks is shown to you and, if you agree,
> run. The interfaces the model must respect are the same ones the
> system's own programs are compiled against; `ocaml_signature` lets the
> model read them before it writes.

## 12.8 Step 5: the Agent window

In the graphical session (chapter 10), the MyNOS menu's **Agent**, or the
welcome window's button, opens the same agent in a window.

**Step 1.** The header shows the model (the default profile) and the
tokens used so far. Type the task in the field at the bottom; Enter, or
**Send**, starts it.

**Step 2.** The conversation scrolls above: your task, with an orange
bar; the model's words; each action, after `»`; the first six lines of
each result, red for an error.

**Step 3.** When the agent wants to change something, a box appears in
the conversation, **Allow this?**, with the action, and three buttons
take the place of the field:

```
 ┌───────────────────────────────────────────┐
 │ Allow this?                               │
 │ run: ls /home/user                             │
 └───────────────────────────────────────────┘
 [ Allow ]  [ Deny ]  [ Allow all ]   Allow all: no more questions for this window.
```

**Allow all** holds for the rest of the window's life.

**Step 4.** When the task is done, type a **follow-up**: it continues the
same conversation ("and now put it in a file"). **Recording** opens the
last task's recording in the Recordings window (12.9). The window uses
the default profile and the `net` service only.

![Figure 12-2. A task done in the Agent window: each tool call, its result, and the agent's answer](../screenshots/agent.png)

*Figure 12-2. A task done in the Agent window: each tool call, its result, and the agent's answer.*

## 12.9 What the agent did

The agent records the whole system while it works, with the event
recorder (chapter 11), and saves the recording in `/tmp/agent.trc`. It
marks each call to the model and each tool, so the recording reads as
the story of the task:

```
mynos:/home/user$ trace calls /tmp/agent.trc
189 calls
       ms      took  call
    1.743            # agent(32): model call 1
    2.435    27.465  agent(32) -> llmd(11)  llm/1 Chat ""  =>  Ok
    3.260     0.679    llmd(11) -> fatfs(22)  fs/1 Open ("etc/secrets/llm.env", 0)  =>  Ok 31
   ...
   19.412     0.104    llmd(11) -> registry(2)  registry/1 Lookup "net"  =>  Ok 22
   20.024     3.069    llmd(11) -> netd(9)  net/1 Connect ("10.0.2.2", 47592)  =>  Ok 1
   23.876     0.597    llmd(11) -> netd(9)  net/1 Send (1, (12390 bytes))  =>  Ok 12390
   24.823     3.524    llmd(11) -> netd(9)  net/1 Recv (1, 16384)  =>  Ok (416 bytes)
   ...
   30.645            # agent(32): run_command: ls /home/user
   32.836  8375.962  agent(32) -> consoled(5)  console/1 Read 65536  =>  Ok "y"
   ...
```

(This recording was made with a test provider on the host, at port
47592; with Claude, the connection is `net/1 Connect_tls` to
`api.anthropic.com`.) Read it from the top: the agent asks `llmd`;
`llmd` reads its configuration and goes out through `netd`; then the
tool, and, here, the eight seconds the agent waited for your `y`. The
Recordings and System windows show the same file as a timeline and on
the system's picture.

If another program is recording when a task starts, the agent works
without recording and says `not recorded: another program is
recording`.

## 12.10 Agents that work together — `agentd`, `agent -d`

A machine's agent can be a service: `agentd.byte &` registers `agent`
(protocol agent/1). Another program, or another machine through the IPC
bridge (`ipc import pi400 agent`, chapter 9.10), hands it a task; it runs
there, with that machine's tools and model.

```
mynos:/home/user$ agentd.byte &
mynos:/home/user$ agent -d -b 30000 Ask the Pi how much space its disk has left
```

With `-d` the agent has two tools more: `peers`, the agents it can reach
(this machine's, `here`, and each machine's imported), with what each
offers (its processor, its models, its tasks, its free memory); and
`delegate`, a task given to one of them and followed to its end. The
model decides what to hand over and to whom. With `wait` set to `no`,
`delegate` hands the task on and returns at once, and `results` later
waits for every task handed on that way and gives their final words: a
model that asks for several tools in one answer (most do) has its parts
run at the same time, where waiting for each would run them one after
the other. A task handed on that way still counts against its asker's
budget, for all of its own, until it ends.

What holds, whoever asks:

- **a budget**: a task without one (tokens or money) is refused;
- **who may ask**: this machine's programs, and the machines whose keys
  the bridge proved (9.10);
- **who confirms**: what changes things on a machine is confirmed by
  that machine's owner, through its approvalsd (12.6: `approve`, the
  window, the page, Telegram); only this machine's programs may give a
  task pre-authorized;
- **a lease**: a task lives while its asker follows it; if nobody asks
  about it for its lease (a minute by default), it stops, and its
  question goes away;
- **whose account**: a task another machine gave uses this machine's
  models on that machine's account: `llmd` counts it as that machine's
  use (`llm -u`, `claude@pi400`) and holds it to its limit
  (`LLM_<NAME>_REMOTE_DAY_COST`);
- **how deep**: a task may hand parts on, and those parts theirs, three
  times at most; each part's budget comes out of what its asker has
  left.

### Offers: a contract net

Rather than choose a machine itself, an agent can **call for offers**:
it says what the task needs (a model that sees pictures, or not) and its
budget; every agent it reaches answers with an offer, or says why not.

```
mynos:/home/user$ agent -d -b 40000 Find who can read the picture /home/user/plate.png and have them do it
  ... offers: a call for offers
  here: offer 1, model claude (sees), the budget costs at most 0.5 there, 0 task(s) running, 40 MB free
  pi400: offer 7, model local (sees), no price said, 1 task(s) running, 210 MB free
  ... accept_offer pi400 7
```

Each machine answers by its owner's rules, in `/etc/agent.env` (read at
each call; every line is optional):

```
AGENT_TASKS=3           # tasks at once (offers held count too)
AGENT_LEND=local        # the profiles other machines' tasks may use:
                        # all (the default), none, or names: claude,local
AGENT_SERVICES=net      # the typed services whose requests its tasks get
                        # as tools (none by default: net's would double
                        # what each model call carries)
```

and then by what fits: a model that calls tools, that sees if the task
needs it, with prices if the budget is money, and today's limits of its
`llmd` leaving room for the budget (for that machine, too); of those, the
cheapest for the budget. An offer is held a minute, for its caller only;
the tools `offers` and `accept_offer` (with `-d`; `wait` as for
`delegate`) take one and drop the others. A program does the same with
`Agents.announce`, which takes the cheapest offer, then the least loaded,
counting the tasks it gave each machine already: parts called for at
the same time spread over the machines (module `Agents`, `agents.mli`).

A program that hands a task to a machine of its choosing can name
others to fall back on: `Agents.delegate_to ~instead:["here"] "pc"
task` gives it to `pc`, and to this machine if pc's agent cannot be
reached or goes away while it works (a part given again may have done
some of its work where it fell).

Which machine does what is not set anywhere: it comes from the offers,
which come from each machine's models, load, limits and rules. A task
that took an offer may call for offers for its parts in turn.

### Stop everything

```
mynos:/home/user$ agentd.byte stop
stopped: 2 task(s) here; passed on to the peers
```

Every task of this machine's agentd is cancelled, its offers dropped, new
tasks refused for 30 seconds; and the stop is passed on to every other
machine's agent reachable from here, which does the same and passes it
on in turn, once. From the phone: `/stop` to the bot. `agentd.byte tasks`
(`/tasks`) lists the tasks.

A message for a task already running (a correction, a fact it lacks)
goes with `Agents.Tell`: its model reads it with its next tool's
result, with who sent it.

## 12.11 The board — `boardd`, `board`

Offers still have someone choose. On the **board** nobody does: tasks,
results and notes are written in one place that the machines share, and
each machine's agent takes what fits it. One machine runs it; the others
import it through the bridge.

```
mynos:/home/user$ boardd.byte &
mynos:/home/user$ board post -b 20000 Count the words of every .txt file on the disk
task #1
mynos:/home/user$ board
#1 task taken (pi400), by pc, 20000 tokens: Count the words of every .txt file on the disk
```

A machine's agentd works from the board when its rules say so, in
`/etc/agent.env`:

```
AGENT_BOARD=board        # this machine's; on the others: pc/board
```

Then, while it has room (`AGENT_TASKS`), it takes the oldest open task
that fits it, by the same rules as an offer (12.10): its models, what it
lends, the limits left for the task's author, who pays. It follows the
board's changes as they come, and takes one task at a time, waiting a
second after each for every task it runs: a machine with less to do, or
whose news of the board come later, gets the next one. Taking a task is
for one machine only; it holds it while it renews it. If that machine
falls silent (it crashes, the link goes down), the task is open again
after half a minute, for another one. When the task ends, its result is
posted under it. What it does is still confirmed by the owner of the
machine that runs it.

Its agent has three tools more: `board_read`, `board_post` (a part of
its task, for another machine to take, its budget out of its own; or a
note) and `board_wait` (its parts' results). A **note** written under a
task reaches that task's model while it works, with who wrote it:

```
mynos:/home/user$ board note -u 1 Skip the files in /home/user/tmp
```

`agent -B board` gives the same tools to an agent started by hand.

The board names who wrote and who took each item, from the bridge (a
machine whose key it proved); it is never the writer's word. A task
needs a budget; a part's is no larger than its task's; parts go three
deep at most. `board show ID` shows a task and everything under it,
`board watch` the changes as they come, `/board` on Telegram the tasks
open or taken and the latest items. Stop everything (`agentd stop`,
`/stop`) drops the board's tasks too, as `board stop` does. The board is
kept in memory: it starts empty with `boardd`.

## 12.12 Watching them — the Agents window

The MyNOS menu's **Agents** (`agents.byte`) shows the agents of the
network at work, live, as the System window shows one machine's
processes (10.11):

- **a column for each machine** whose agent answers: this one's agentd
  and every `MACHINE/agent` imported through the bridge. At its top, its
  card (processor, models, those that see, free memory) and a bar: the
  tokens its tasks used, against the busiest machine's, so how the work
  is shared out shows at a glance. Below, its tasks, coloured by state
  (blue running, green done, red stopped, grey cancelled), with their
  cost and who gave them; a line comes from the column of the machine
  that gave a task still running;
- **the board** (`board`, `$MYNOS_BOARD`, or the first one imported), as
  a tree: open tasks in amber, taken in blue, then done, failed,
  dropped, their results and notes under them;
- **what changed**: a log, a line for each task started or ended, each
  item of the board written or changed, each machine that came or went;
- at the top, **the measures**: the machines, the tasks running, done
  and stopped, the tokens used, what this machine's models cost today
  and its limit, the questions waiting (a button opens the Approvals
  window); and **Stop everything**, which asks for a second click, then
  stops every task here, on every machine reachable and on the board.

A click on a task, or on an item of the board, shows it whole at the
bottom. The window only reads (cards, task lists, the board's
changes): watching a task does not keep it alive. `agents.byte --once`
prints the same, once, as text.

The window shows what the agents did; to see how, every message between
the machines and every call each one made for a task, record them
together: `trace -m pc,pi400` on the machine that gives the task, with
`traced` on the others (22.8). In Perfetto each machine's processes come
together, an arrow joins every message between them, and the marks show
each task's start and end (`agentd`) and each model call and tool (the
agent).

## 12.13 Comparing the ways — `agentbench`, `trace measure`

A task can reach the agents of several machines in three ways: handed
to a machine you choose (`delegate`), announced so that the machines
offer and the best offer is taken (the contract net), or posted on the
board for whichever machine has room. `agentbench` gives the same task
in each way, as parts at once, and `trace measure` says from a
recording of the machines what each way cost them:

```
mynos:/home/user$ trace -m a -o /home/user/d.trace agentbench -m here,a delegate [read_file] /etc/ipc/name
agentbench: delegate, 4 parts, 5000 tokens each, among b, a
agentbench: part 1 on b: done in 4.47 s: tool said: b
agentbench: part 3 on b: done in 4.49 s: tool said: b
agentbench: part 2 on a: done in 5.32 s: tool said: a
agentbench: part 4 on a: done in 5.33 s: tool said: a
agentbench: 4 done, 0 failed, in 5.34 s; a 2, b 2
mynos:/home/user$ trace measure /home/user/d.trace
== measures: 5.33 s, from the bench's start to its end (delegate, 4 parts)
tasks: 4 (4 done), 16.89 s of tasks, 8 model calls, 144 tokens, cost 0.00184
between the machines: 16 messages, 544 bytes (4.0 messages a task)
b: 2 task(s) (2 done), 8.55 s of tasks (51%), busy 4.29 s, 4 model calls, 72 tokens; sent 8 messages, 282 bytes
a: 2 task(s) (2 done), 8.34 s of tasks (49%), busy 4.24 s, 4 model calls, 72 tokens; sent 8 messages, 262 bytes
balance: the busiest machine did 1.01 times an even share (1.00 even, 2.00 all on one)
task 1 on b, for here: done in 4.28 s (from 0.04 s), 36 tokens: [read_file] /etc/ipc/name
...
```

This is the test suite's run (lane h: machines `a` and `b`, the task
given on `b`); the task's words need no quotes (`trace` runs the
command with `sh -c`), and each part's model here is a fake one that
calls the tool named in brackets.

`contract` and `board` in place of `delegate` give the other ways (the
board's way needs `AGENT_BOARD` in each machine's `/etc/agent.env`,
12.11). The measures come from the marks in the recording: `agentd`'s
at each task's start and end (with the tokens and money it used, and of
the tokens in those read from the provider's cache and written to it:
`(of them in the cache: 80 read, 80 written)`), the
agent's at each model call, the bridge's at each message (with its
bytes); a machine's tasks are added up (`of tasks`) and laid over one
another (`busy`: time with one at least). `trace measure` reads any
recording with agents' tasks in it, not only the bench's.

`model` gives the whole task to this machine's agent with the tools to
hand work on (12.10), and lets its model share the work out; its TASK
can be `@FILE`, a file's text.

What the test suite measured (two machines in QEMU, a fake model
that takes 2 s an answer, 4 parts each reading a file, 3 tasks at once
on each machine):

| Way | Time | Messages between the machines | Parts (a, b) | Balance |
|---|---|---|---|---|
| delegate, in turn | 5.2 s | 16, 544 bytes | 2, 2 | 1.03 |
| contract net | 6.6 s | 26, 940 bytes | 2, 2 | 1.01 |
| a model hands the parts on, at once | 10.4 s | 16, 544 bytes | 2, 2 | 1.00 |
| board | 8.3 s | 38, 1793 bytes | 2, 2 | 1.00 |
| board, a's agent falls | 38 s | 10, 807 bytes | 0, 4 | every part done |
| delegate, a's agent falls | 8.6 s | 7, 276 bytes | 0, 4 | every part done |

The tokens and the cost of the parts are the same in every way (the
work is), so what a way costs is time and messages: handing parts to
chosen machines is quickest and asks least; the contract net asks every
machine about every part; a model that coordinates adds its own calls
(three here, 2 s each); the board's parts wait for the machines to see
them and take them one at a time, and it costs the most messages. When
a machine's agent falls, delegation gives its parts to the next machine
at once; the board waits for the lease to run out (30 s). Why, and what
changed after the first measures: `doc/decisions/agents.md`, *The
measures*.
