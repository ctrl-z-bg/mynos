# Decision: MyNOS agents that work together across machines

- **Issues:** mynos-hhmr (the epic) and its children: .1 pictures in
  llm/1, .2 what a model can do (`Models`), .3 imaged encodes, .4 the
  agent sees, .5 llmd's daily limits, .6 a task's budget, .7
  confirmations as a service (approvals/1), .8 a Telegram bot. Relies on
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
  model, not a part of the system. Not yet: the symmetric requests (tell,
  offer, accept) on which emergent distributions will be tried; llmd sees
  a delegated task as agentd's, a local caller (its machine's limit holds
  through the task's budget).

## Next, as proposed

- The board, a task's tree and log; the recorder across machines (a
  task's id carried by `ipcd`, recordings merged for Perfetto); a
  window that shows the network's tasks, costs and questions, and a
  "stop everything".
- Services written by agents, in a sandbox (the services a process may
  reach, its files, its memory and processor time), approved by a
  person, ending with their task (sgcd's lifecycle, mynos-p44u).
- Devices, simulated first (a robot in a window, a drone in ArduPilot's
  simulator over MAVLink, a camera of pictures), then real ones through
  a Linux machine that speaks the bridge's frames.
