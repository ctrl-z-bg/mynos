# Decision: MyNOS agents that work together across machines

- **Issues:** mynos-hhmr (the epic) and its children: .1 pictures in
  llm/1, .2 what a model can do (`Models`), .3 imaged encodes, .4 the
  agent sees, .5 llmd's daily limits, .6 a task's budget, .7
  confirmations as a service (approvals/1), .8 a Telegram bot, .9
  agentd and agent/1, .10 the contract net and stop everything, .11
  tell, .12 the board, .13 the Agents window and the recorder across
  machines, .14 the measures, .15 what they showed. Relies on
  mynos-3vfk (typed IPC between machines; .4, the remote caller's
  identity) and mynos-o6qh (WireGuard).
- **Date:** 2026-12-05
- **Status:** the direction decided by the owner on 2026-12-05, from a
  proposal written that day (kept outside git, `tmp/agenti-distribuiti.md`
  in the main checkout); its first pieces built (below). The later phases
  are proposals until the owner takes them up.

## What it is for

The owner's idea: once typed IPC between machines is easy to set up, a
trusted network of MyNOS machines whose agents talk to each other. A
task is given to one of them; they share it out and carry it out
together, on their own, with tools to watch them, logs, and a way for a
person to read reports and to steer. They may write and start services
on their own machine for the common goal: a system that adapts itself.
Devices join it as services: a webcam, a robot, a drone.

MyNOS has most of the parts in the right place: every service speaks a
typed protocol and describes itself (`Wire`, `describe`, `Tools`), the
agent uses any service as its tools, the event recorder sees every
message, and the IPC bridge (`ipcd`) carries a service to another
machine by name. Agents talking to agents is one more typed service.

## Decided (the owner, 2026-12-05)

1. **Coordinated first, emergent as the goal.** The first versions have
   an agent that splits a task and hands its parts to others. But the
   aim is a distribution that *emerges* from agents talking to each
   other. So the protocol between agents is symmetric, between peers
   (tell, ask, offer, request, accept, decline, subscribe), and the
   coordinator is one behaviour built on it, not the system's shape.
   Mechanisms to try and to compare with the coordinated version: a
   contract net, a shared board as stigmergy, capabilities and load
   passed from peer to peer, services that move or copy themselves
   towards their users, roles that emerge. Measured on the same task:
   time, cost, messages, load balance, holding when a machine falls,
   quality.
2. **What stays fixed, whatever emerges:** budgets belong to the
   machines' owners; permissions only narrow when passed from an agent
   to another; a task lives only while someone keeps renewing it; "stop
   everything" is a message every machine obeys and passes on; the
   limits of physical devices are kept by their services, not by the
   agents.
3. **A person answers from where they are:** a window in MyNOS, a page,
   and a Telegram bot, useful beyond the agents too (notifications,
   commands). A task can also be **started pre-authorized**: a policy
   given at its start says what it may do; outside it, it asks (on
   Telegram) or is refused. A budget is always required.
4. **Several llmd, the costs shared.** Each participant lends their own
   llmd, with their own keys, which never leave their machine; a pool of
   profiles chooses among them by what a model can do and what it costs,
   one conversation staying on one llmd. Each owner sets what they lend.
5. **Models that see.** A picture from a robot's camera, a screenshot:
   llm/1 carries pictures, and says which models take them.

## Built (2026-12-05)

- **Pictures in llm/1** (.1, .2): an `Image` block; `Models`, what each
  profile's model can do (images, tools, context, prices), from
  `llm.env`; refused, never dropped, for a model that cannot take them.
  doc/decisions/llm.md, "Pictures".
- **imaged encodes** (.3): PNG and JPEG (stb_image_write), a picture
  made smaller in one call (`Images.recode`).
- **The agent sees** (.4): `read_file` on a picture and a `screenshot`
  tool give a model that sees the picture itself.
- **The owner's limits** (.5): per profile and in all, a day, in llmd;
  `Usage`, `llm -u`. llmd's memory with large pictures measured and cut.
- **A task's budget** (.6): `agent -b TOKENS`, `-c COST`.
- **Confirmations as a service** (.7): approvals/1, served by
  approvalsd, started by init. An agent started with `-a SERVICE` (or
  `MYNOS_APPROVALS`) asks it instead of the console and waits; a person
  answers with `approve` (the list, `approve ID y|n|a`, `approve -w` to
  answer as they come), on this machine or on another through the
  bridge (`agent -a pc/approvals` on a Pi, `approve` on the PC). A
  question whose asker has ended is dropped. An answer may carry a note,
  given to the model with the tool's result: "yes, but…", "no: do this
  instead". `post`, `result` and `withdraw` let a program ask without
  waiting and answer itself: the agent window posts its questions and
  takes the first answer, its own buttons' or another place's. The
  Approvals window (`approvals.byte`) and a page of httpd, `/approvals`
  (off until `/disk/approvals.key` holds a key; then a cookie, its forms
  from this server only) answer them too. The asker says who it is
  (`agent (pid 14) on pi400`, from `/disk/ipc/name`): across machines
  this is its word until the bridge names remote callers (mynos-3vfk.4).
- **Who may answer** (mynos-tvlq, 2026-12-24). Any caller could, the asker
  too. Now approvalsd looks at who sent the answer, as secretsd does with a
  key's reader: `approve`, `approvals`, `httpd` or `telegramd`, and every
  process above it, up to init, a shell, ssh's server or a program of the
  session that starts those. So `approve 1 y` run by an agent is refused
  wherever it stands in the line; also a program that became `approve` by
  execve, and one whose parent has ended (its parent is then 0, not init). From
  another machine: the same four, as its bridge says, its key proved, and
  never for a question that came from that machine. `result` and `withdraw`
  are the asker's only. No request changed, and nothing to configure.
  Considered: "never the asker or its children" alone, which leaves the
  answer to a second program of the same author, and to usbd's borrower,
  since usbd is the asker; a key typed at each answer, which people would
  stop reading. Input typed through display/1 was the way
  around (mynos-ljp7, the same day): displayd gives it to vncd only, vncd
  to sshd and httpd only (remote-display.md), by the same rule, now
  libmynos's `mynos_notPersons`. What stays open: a process's name, which is what its spawner claims
  (mynos-ga6n), a program that writes what a person's shell will run, and
  `ssh` to this same machine, if its own key is among those let in.

- **The Telegram bot** (.8): telegramd, started by init, ends at once
  without a token in `/disk/telegram.env`. It pairs with one chat by a
  code of six digits (the log, `/disk/telegram.code`; `/start CODE`),
  then answers that chat only. approvals/1's questions go there with
  buttons; `y`, `n` or `a` and a note answer with the note (the question
  replied to, or the only one waiting); `/status`, `/pending`; telegram/1
  (`telegramd send TEXT`) for any program's message. Long polling over
  HTTPS: no port opened. Chat and update ids are floats (an OCaml int is
  31 bits on the i386); the token never goes to the log. Tried by the
  owner from his phone on 2026-12-05: the pairing, a click that let an
  agent run a command, a note that reached its model.

- **A machine's agent as a service** (.9): agentd, protocol agent/1
  (module `Agents`): `card` (its name, processor, models and whether
  they see, tasks running, free memory), `delegate` (a task: its id),
  `events` (from the nth, waiting), `status`, `tasks`, `cancel`. What
  holds, whoever asks: a budget (tokens or money) or the task is refused;
  only local programs and machines whose keys the bridge proved
  (mynos-3vfk.4) give tasks; the actions of a task are confirmed by the
  owner of the machine that runs it (its approvalsd: approve, the window,
  the page, Telegram), and only a local caller may give one
  pre-authorized; a task lives while its asker follows it (`events` or
  `status` within its lease), else it is cancelled, its question
  withdrawn. `agent -d` gives an agent two tools, `peers` (the agents it
  can reach: this machine's, and each `MACHINE/agent` imported) and
  `delegate` (a task to one of them, followed to its end): the model
  decides how to share the work out, the coordinator a behaviour of the
  model, not a part of the system.

- **Between peers: a contract net, stop everything** (.10, 2026-12-06),
  the first mechanism from which a distribution may emerge. agent/1
  gains `call` (a call for offers: what a task needs, a model that sees
  or not, and its budget), answered by `Offer` (the model it would use,
  what the budget may cost there, its load and memory, held 60 s for its
  caller) or `Decline` (why: busy, no model that fits, today's limits,
  nothing lent); `accept` (a task against an offer, its budget no larger
  than called for, run with the offer's model) and `reject`. Each machine
  offers by its owner's rules, `/disk/agent.env` (`AGENT_TASKS`, 3;
  `AGENT_LEND`, the profiles lent to other machines: all, none, names),
  then by what fits: tools, pictures, prices for a budget in money, and
  room left today in its llmd's limits (the profile's, all of them, that
  machine's own); the cheapest for the budget. The asker chooses: the
  tools `offers` and `accept_offer` let the model choose; the library's
  `Agents.announce` takes the cheapest, then the least loaded, then the
  most free memory. agentd's tasks have the same tools (and `peers`,
  `delegate`): a task that took an offer may call for offers for its
  parts, hierarchies that come from the task. What stays fixed:
  - **depth**: a task handed on more than 3 times is refused;
  - **budgets only narrow**: a part gets at most what its asker's budget
    has left (in tokens), less what the parts before it used; a task with
    a budget in money only hands nothing on;
  - **whose account**: a task from another machine runs on that
    machine's account: agentd asks llmd with `Chat_for (machine, chat)`
    (llm/1, new, refused from across the bridge), counted and limited as
    that machine's use (`LLM_<NAME>_REMOTE_DAY_COST`), the gap left by .9;
  - **stop everything**: `stop` (an id) cancels every task here, drops
    the offers, refuses new tasks for 30 s, and is passed on to every
    `MACHINE/agent` reachable, once per id. `agentd.byte stop`, `/stop`
    to the Telegram bot; `agentd.byte tasks`, `/tasks`.

  A part handed "here" by a task another
  machine gave runs on this machine's account (its budget still narrows).
  The measures that compare the coordinated and the emergent way
  (time, cost, messages, balance) wait for the merged recordings.

- **The board** (.12, with .11, 2026-12-06), the second mechanism:
  stigmergy. boardd serves board/1 (module `Board`), on one machine, the
  others reaching it through the bridge: items (task, result, note),
  each with its author and taker named by the board from the bridge's
  identity (a machine that proved no key only reads), a parent, a budget
  (a task's: required, no larger than its parent's, three deep at most),
  a state (open, taken, done, failed, dropped). `changes` since a
  version, waiting: the subscription. `take` gives an open task to one
  taker, held by a lease it renews; a lease run out leaves it open again,
  so a machine that falls is replaced by whichever takes it next.
  `finish` posts the result under the task. Nobody assigns anything:
  each agentd whose rules name a board (`AGENT_BOARD`) takes, while it
  has room, the oldest open task that fits it, by the same rules as an
  offer (its models, what it lends, the author's limits; the author's
  account in llmd), and runs it as its own task, confirmed by its owner.
  Its agent gets `board_read`, `board_post` (parts, notes) and
  `board_wait`; a note written under a task reaches its model with the
  next tool's result (`Agent.run ~inbox`), as agent/1's `tell` does for
  a task handed directly (.11). `board` (the tree, post, note, show,
  watch, stop), `agent -B`, `/board` on Telegram; stop everything drops
  the board's tasks. Kept in memory, one board: replication, and a
  board that survives its machine, are not built.

- **The Agents window** (.13, 2026-12-06): the network's agents watched
  live, as the System window watches one machine's processes (the
  owner's wish: a monitor in a window, beside the recordings for
  Perfetto). A column per machine whose agent answers (card, the tokens
  its tasks used as a bar: the balance of the work; its tasks by state,
  a line from the machine that gave a running one), the board as a tree,
  a log of what changed, the measures (machines, tasks running, done,
  stopped, tokens, today's cost here, questions waiting) and Stop
  everything (two clicks). It only reads `card`, `tasks` and the board's
  `changes`, from a domain of its own every 2 s: watching renews no
  lease. In the MyNOS menu with the Approvals window; `agents --once`
  prints the same.

- **The recorder across machines** (.13, 2026-12-07): `trace -m
  pc,pi400` records this machine and the others at once (their
  `traced`, protocol `trace/1`, imported as `pc/trace`) and joins the
  recordings into one, for `trace calls` and Perfetto. `ipcd` marks
  every message it carries with its channel and its number on it, the
  same on both machines: that is the id carried, and each message
  becomes an arrow from one machine's track to the other's; the same
  messages, with the start of each recording, place the machines'
  clocks (as NTP does). `agentd` marks each task's start and end, the
  agent its model calls and tools. How it is built:
  doc/decisions/tracer.md, "Across machines".

- **The measures** (.14, 2026-12-08): the same task given out in the
  three ways and measured from the joined recordings. `agentbench`
  gives a task as parts, all at once: `delegate` (to the machines named,
  in turn: a coordinator that knows them), `contract` (each part
  announced, the best offer accepted; called again while everyone is
  busy) or `board` (posted, taken by whoever has room). `trace measure`
  reads a recording back: the time from the bench's start to its end,
  each machine's tasks (added up, and laid over each other: busy), model
  calls, tokens and cost, the messages and bytes between the machines,
  and the balance (the busiest machine's work against an even share:
  1.00 even, the number of machines when one did all). For that,
  `agentd`'s end mark carries the tokens and money a task used
  (`Agent.cost`, new) and `ipcd`'s marks a frame's bytes (nettools 1.7).
  Lane h runs it on two machines in QEMU, a fake model inside each
  (`tests/ipc/fakellm.ml`, 2 s an answer: the segment has no way out to
  the host's), 4 parts that each read a file (two model calls), 3 tasks
  at once on each machine:

  | Way | Time | Messages, bytes | Parts (a, b) | Balance |
  |---|---|---|---|---|
  | delegation, in turn | 5.3 s | 16, 544 | 2, 2 | 1.01 |
  | contract net | 6.0 s | 32, 1184 | 3, 1 | 1.53 |
  | board | 10–16 s | 50, 2781 | 2, 2 | 1.00 |
  | board, a's agent killed | 40 s | 8, 971 | 0, 4: all done | |
  | delegation, a's agent killed | 4.5 s | 6, 210 | 2 failed, 2 | |

  What they say:
  - **The work costs the same tokens in every way** (144, the same
    model calls): coordination costs time and messages, not tokens,
    while a program coordinates. A model that coordinates (`agent -d`,
    its `delegate` and `accept_offer` tools) adds its own calls, and
    waits for each part before the next: its parts go one after the
    other, where the bench's go at once.
  - **Delegation** is quickest and cheapest in messages (4 a part: the
    task, its answer, its events until the end) and even by
    construction; it knows nothing of a machine that falls: the parts
    there fail ("recv: broken") and nobody gives them to another.
  - **The contract net** asks every machine about every part (twice
    delegation's messages: the calls, the offers, the accept, the
    rejects). Parts called for together see the same loads, so the
    asker's rule (cheapest, least loaded, then most free memory) sent
    three of four to the machine with more memory free: 1.53. It also
    found a fault: a machine's offers were counted and held in two
    steps, so calls arriving together got more offers than
    `AGENT_TASKS` allowed (four for three); now one step.
  - **The board** is slowest: nobody hands anything, each agentd takes
    one task every 2 s (its round), so parts start 2 s apart, and each
    reads the whole board every round and renews its leases: the most
    messages, growing with the board. But it is the one way that
    survives a machine falling: a's part, taken before its agent was
    killed, was open again when the lease ran out (30 s) and b took
    it; every part done, in 40 s instead of about 10.

  Not measured yet: quality (a real model's answers, at its owner's
  cost); a machine that falls whole (here its agent is killed, the
  machine and its recorder stay: a machine gone takes its part of the
  recording with it); more than two machines.

- **What the measures showed, done** (.15, 2026-12-08):
  - **the board** is followed as a subscription (its changes since the
    last version, waiting 2 s at most), not read whole every 2 s; a
    machine takes one task at a time, then waits a second for each task
    it runs, so that a machine with less to do, or whose news of the
    board come later (through the bridge), takes the next;
  - **the contract net** spreads: `Agents.best` adds to a machine's load
    the tasks this program gave it and that have not ended, and agentd's
    offer says its load without the offers held for the same asker (in
    a random order when it called for parts together);
  - **a coordinating model** hands parts on without waiting: `delegate`
    and `accept_offer` take `wait: no`, the new tool `results` waits for
    them; a task handed on counts its whole budget against its asker's
    until it ends;
  - **delegation after a fall**: `Agents.delegate_to ~instead` gives a
    part to the next machine when its own cannot be reached or goes
    away while it works (not when it refuses, nor when the task ends by
    itself); agentbench's `delegate` does so.

  Measured again (lane h, alone; `model`: the fake model asks for the
  four `delegate`s in one answer, then `results`):

  | Way | Time | Messages, bytes | Parts (a, b) | Balance |
  |---|---|---|---|---|
  | delegation, in turn | 5.2 s | 16, 544 | 2, 2 | 1.03 |
  | contract net | 6.6 s | 26, 940 | 2, 2 | 1.01 |
  | a model coordinates | 10.4 s | 16, 544 | 2, 2 | 1.00 |
  | board | 8.3 s | 38, 1793 | 2, 2 | 1.00 |
  | board, a's agent killed | 38 s | 10, 807 | 0, 4: all done | |
  | delegation, a's agent killed | 8.6 s | 7, 276 | 0, 4: all done | |

  The board went from 10–16 s and 50 messages to 8.3 s and 38; the
  contract net from 3/1 to 2/2, with fewer messages (26: fewer calls
  made again); delegation now finishes every part when a machine's
  agent falls, at once, where the board waits for the lease. A model
  coordinating costs its own calls (three, 6 s of the 10.4). The
  board's balance still depends on the distance to it: its own machine
  sees a new task first, and in some runs took three of four.
- **A real model, first measure** (2026-12-08, the owner's llm.env,
  profile claude: Opus 5.5): one machine on QEMU's user network (lane
  h's segment has no way out), agentbench's four ways, four parts
  "name a prime number greater than N" (10, 20, 30, 40), 20000 tokens
  each:

  | Way | Time | Model calls | Tokens |
  |---|---|---|---|
  | delegation | 5.7 s (one part 5.6 s) | 4 | 27811 |
  | contract net | 1.9 s | 4 | 27845 |
  | board | 9.3 s | 4 | 30199 |
  | the model coordinates | 7.8 s | 7 | 30140 |

  Every answer right. Opus split the task itself, the four `delegate`s
  in one answer with `wait: no`, then `results`: the parts ran at once
  (busy 1.6 s of 4.3 s of tasks). In all 138302 tokens in, 1017 out:
  about **7000 tokens in a call, for a one-word answer**, nearly all the
  agent's fixed context (its system prompt, and every tool: its own,
  the net service's, the packages', `Agents.tools`, `Board.tools`).
  With a real model that context, not the ways' messages, is the cost:
  mynos-xz8z (a part gets a short prompt and only the tools it needs;
  llmd counts and prices cached tokens apart). Cached tokens have
  their own prices, which differ by model: a read is 0.05 of the
  price in on Opus 5.5 (0.1 on most models, 0.025 on Fable 5.2), a
  write 1.25 (a 5-minute entry, llmd's); llmd adds both to the tokens
  in, priced as such. And an entry can be read only once the answer
  that wrote it has begun: four parts sent at once with the same
  prefix all write it, and none reads. On one machine the board runs
  the parts one after another (a worker waits a second for each task
  it runs). llmd said 0 spent: the profile has no prices yet.
- **The context and the cache, done** (mynos-xz8z, 2026-12-08):
  - `agent -C` says what every model call carries before the
    conversation (`Agent.context`), and agentd logs it for each task:
    15395 bytes in 30 tools, half of them the net service's 17
    requests; the system prompt 2631, the agent's own tools 2864,
    `Agents.tools` 2241, `Board.tools` 1445;
  - agentd's tasks get no typed service's tools unless its rules say
    (`AGENT_SERVICES=net`): `run_command`'s fetch and `run_ocaml`'s
    `Net` do the same. 7936 bytes in 13 tools;
  - llmd counts and prices the cached tokens apart, and marks the
    system prompt for the cache: tools and system prompt are a prefix
    every task shares (decisions/llm.md); agentd's marks and `trace
    measure` say each task's reads and writes.

  Measured again with Opus 5.5, the same four ways:

  | Way | Tokens before | after | Of them, cache read / written |
  |---|---|---|---|
  | delegation | 27811 | 14308 | 14280 / 0 |
  | contract net | 27845 | 14308 | 14280 / 0 |
  | board | 30199 | 16708 | 12237 / 4443 |
  | the model coordinates | 30140 | 16724 | 16316 / 380 |

  Every answer right. Half the tokens, and most of what is left read
  from the cache at 0.05 of the price: a distinct prefix written once
  (the board's tools make another), then read. Without the system
  prompt's mark, every part wrote an entry of its own (14280 written,
  0 read, the four parts at once). Parts sent at once into a cold
  cache still all write: none can read what another is still writing.
- Measures still to take: a model's quality on real tasks, and how it
  chooses among the ways; more than two machines; a machine that falls
  whole. The person's `agent` and the Agents window still get net's
  tools (`-s net` by default).
- Services written by agents, in a sandbox (the services a process may
  reach, its files, its memory and processor time), approved by a
  person, ending with their task (sgcd's lifecycle, mynos-p44u).
- Devices, simulated first (a robot in a window, a drone in ArduPilot's
  simulator over MAVLink, a camera of pictures), then real ones through
  a Linux machine that speaks the bridge's frames.
