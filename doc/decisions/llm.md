# Decision: language models as a service

- **Issue:** mynos-wsd (an "AI-OS" direction, from Alessandro's idea)
- **Date:** 2026-11-17
- **Status:** accepted (2026-11-17); all four steps implemented the same
  day: `llmd`, `llm/1` and `llm`; `ask`; descriptions and `Tools`; `agent`.

## The idea

MyNOS has a high-level language (OCaml), typed services, and an event
recorder that shows every message between processes. Language models are
becoming a commodity, called like any other service; the interesting part
is what sits above them: agents that use the system's own services as their
tools, with the recorder showing what they did. The plan, in order:

1. **`llmd`**, a service with the protocol `llm/1`: one way for any program
   to ask a model, whichever provider runs it;
2. **`ask` in `sh`**: a request in natural language; the system proposes a
   command, and runs it only once confirmed;
3. **protocols that describe themselves**: a typed service answers a
   `Describe` request with its requests and their types, from which a
   model's tools are made;
4. **an agent loop in OCaml**, with the recorder on.

Then the GUI. This note is about step 1, and what all four rely on.

## Choices

### 1. Optional

Nothing in MyNOS depends on a model. `llmd` starts from `init.rc` like the
other services; without a configuration it answers every request with "no
model configured: see /disk/llm.env", and `ask` and the agent say so. The
system boots and works the same with or without it.

### 2. Configuration: a `.env` file

`/disk/llm.env`, with the syntax of a `.env` file (`NAME=value`, `#`
comments, optional quotes): what one keeps API keys in elsewhere. `/disk`
is the only place that survives a reboot, where `ca.pem` already is. `llmd`
reads it at every request, so an edit takes effect at once.

On the host, `llm.env` at the root of the repository (ignored by git;
`llm.env.example` is the reference) is copied into the demo's disk image by
`tools/run-demo.sh` each time it starts: the keys are kept where they are
kept for any other project, and MyNOS gets them.

Several **profiles**, each a name (lower case in requests):

```
LLM_DEFAULT=claude
LLM_CLAUDE_API=anthropic          # anthropic | openai
LLM_CLAUDE_MODEL=claude-opus-5-6
LLM_CLAUDE_KEY=sk-ant-...
LLM_CLAUDE_URL=...                # optional: the API's base, with /v1
LLM_CLAUDE_MAX_TOKENS=16000       # optional
LLM_CLAUDE_EFFORT=high            # optional (anthropic)
LLM_CLAUDE_FALLBACKS=default      # optional (anthropic)
```

**The key in MyNOS.** MyNOS has no users and its file services do not check
who reads what: any program in MyNOS can read `/disk/llm.env`. For a
development system that is acceptable, and said. Who does not want the key
inside MyNOS points `URL` at a proxy on the host (`http://10.0.2.2:PORT/v1`)
that adds it, and leaves `KEY` empty. (Since then: the key is in `/etc/secrets`,
read by llmd alone (secretsd), and there are users, `users.md`.) When MyNOS has users (identity is
there since `identity-and-permissions.md`), the file becomes `llmd`'s.

### 3. Providers: two APIs cover them

Most providers speak one of two HTTP APIs:

- **`anthropic`**: Claude's Messages API (`POST {URL}/messages`, headers
  `x-api-key` and `anthropic-version`), default URL
  `https://api.anthropic.com/v1`;
- **`openai`**: the Chat Completions API (`POST {URL}/chat/completions`,
  `Authorization: Bearer`), default URL `https://api.openai.com/v1`. Spoken
  by OpenAI (ChatGPT's models), and by the servers one runs oneself:
  **vLLM** (`http://HOST:8000/v1`), **Ollama** (`http://HOST:11434/v1`),
  llama.cpp's server, LM Studio; and by routers such as OpenRouter.

So `llmd` has two adapters, not one per provider. A model "on the host"
(Ollama, vLLM, reached at 10.0.2.2) is the local model worth having; one
running inside MyNOS (i386, one CPU, no vector unit to speak of) would be
a toy.

Requests are not streamed: an answer comes whole (`max_tokens` defaults to
16000, and `llmd` waits up to 5 minutes for it). Streaming can come with
the GUI, where text appearing as it is written matters.

For Claude: thinking is left to the model's default (adaptive on current
models); `EFFORT` sets `output_config.effort`; `FALLBACKS=default` turns on
the server-side fallback when a model declines a request (beta
`server-side-fallback-2026-07-01`), and is on in the example. For OpenAI's
own API the token limit is sent as `max_completion_tokens` (its newer
models refuse `max_tokens`); other `openai` servers get `max_tokens`.

### 4. The protocol `llm/1`

Typed IPC (`typed-ipc.md`), the same for every provider:

```ocaml
type block =
  | Text of string
  | Tool_call of { id : string; name : string; input : string }  (* JSON *)
  | Tool_result of { id : string; content : string; error : bool }
  | Opaque of string     (* a provider's block, as JSON, given back as is *)

type message = { role : [ `User | `Assistant ]; content : block list }
type tool = { name : string; description : string; schema : string }

type chat = {
  profile : string;          (* "" : the default *)
  system : string;
  messages : message list;
  tools : tool list;
  max_tokens : int;          (* 0 : the profile's *)
}

type stop = End | Tool_use | Max_tokens | Refusal | Other of string
type answer = {
  content : block list; stop : stop; model : string;
  input_tokens : int; output_tokens : int;
}

type _ request =
  | Profiles : (string * string * string) list request  (* name, api, model *)
  | Chat : chat -> answer request
```

- **Tools from the start**: steps 3 and 4 need them, and both APIs have
  them, in different shapes; `llmd` translates (Claude's `tool_use` and
  `tool_result` blocks, OpenAI's `tool_calls` and `tool` messages).
- **`Opaque`**: what a provider returns that the other cannot read (Claude's
  thinking blocks, which must be given back unchanged in a tool loop) is
  kept as its JSON, sent back to the same API and dropped for the other.
- **Keys and URLs never leave `llmd`**: `Profiles` names models, nothing
  else. A provider's error (a bad key, a rate limit) is the call's error,
  with the provider's message.

### 5. `llmd`

In OCaml (`services/llm/llmd.ml`), on the modules `Http`, `Json`, `Net`
and `Ipc`. An answer takes seconds, so requests are served by a few
domains at once (as `httpd`): the main domain accepts connections and
queues them; workers read, call the provider, answer. It needs no
privilege. Argument: the configuration's path (`/disk/llm.env` by
default; the tests give another).

`llm`, a command, to use it by hand: `llm "question"`, `llm -p local
"question"`, `llm -l` (the profiles).

### 6. Tests without keys

`tools/net-peer.py llm PORT` is a fake provider on the host: it speaks both
APIs, checks the headers and the shape of each request (a 400 otherwise,
as the real ones), answers with a text built from the request, and with a
tool call when tools are given. The network test starts `llmd` with a
configuration of two profiles, one per API, on that server, and runs a
tool loop through each. A real provider is tried by hand, with a key.

### 7. `ask` in `sh`

A built-in, since what it proposes must run in the shell itself (`cd`,
variables): `ask [-p PROFILE] REQUEST...`. The model gets, as its system
prompt, what the shell is (its syntax and what it lacks: what only bash
has), its commands (the built-ins and the programs in `PATH`), the
current directory and its files; and one tool, `propose_command`
(`command`, `explanation`). `sh` shows the explanation and the command and
asks "Run it? [y/N]": a key on the console, or a line when its input is a
file. Nothing runs without a yes, in a script either. A model that
answers in text (a question needing no command) has its text shown. The
proposals are commands of `sh`, not OCaml for the toplevel: `ocaml` is
one of the commands it may propose.

### 8. Protocols that describe themselves

Every `Wire` codec carries its **shape** (`Wire.shape`): unit, bool, int,
float, string, options, lists, tuples, named components (`Wire.field`),
variants with named cases, recursive types. A protocol lists its requests
(`Ipc.request_doc`: case number, name, documentation, the shapes of its
arguments and reply, and `safe`: whether it only reads), and a summary.
Every service made with `Ipc.Make` answers a request of protocol
`"describe"` with that description, with no code of its own. netd, in C,
answers it too, from a table written in a compact notation
(`wire_put_shape`: `"(socket:I,max:I)"`); the network test checks that it
is `net.ml`'s.

Descriptions are asked by name (`Ipc.describe`, with a timeout). (When
this was written the registry could not list its names and the services
of 2004 spoke C structures; since 2026-11-18 every service speaks typed
IPC and `Mynos.registered` lists the names.)

From a description alone, module **`Tools`** makes each request a model's
tool: its name (`net_ping`), its documentation, and a JSON Schema of its
arguments; and calls it with JSON, written as the protocol's bytes by
shape, the reply read back as JSON. A program, or a model, can use a
service it was not compiled against: `llm_chat` itself is callable from
JSON. `safe` is for the agent: what changes things is confirmed first.

### 9. The agent

`agent TASK...` (`agent/agent_main.ml`) runs the loop, which is the
library module `Agent` (`mynos-lib/ocaml/agent.ml`, shared with the
agent window, `doc/decisions/gui.md`): the model answers,
its tool calls are carried out, their results sent back, until it answers
with no tool call (or after 20 model calls, `-n`). Its tools:

- its own: `run_command` (one line of `sh`, run by a new `sh -c` with its
  input from an empty file and its output, and its programs' output,
  into a file of `/tmp`, sent back with the exit status), `read_file`,
  `write_file`, `list_directory`; for a model that takes pictures (its
  profile's `images`, from `Models`), `read_file` on a PNG, JPEG, GIF or
  WebP gives the picture itself (an `Image` after the result, no larger
  than 1568 pixels on a side: `Images.recode`, or as it is without
  imaged when it is small), and `screenshot` the graphical session's
  screen (display/1's viewer, `Images.encode`) (mynos-hhmr.4);
- OCaml (mynos-vdj): `run_ocaml` compiles a program with `ocamlc` inside
  MyNOS, against its libraries (`Mynos`, `Net`, `Http`, `Json`, `Llm`,
  `Tools`...). The type checker speaks first: a program that does not
  type-check comes back with the compiler's errors, and nothing runs; one
  that does is shown, confirmed, run. `ocaml_signature` gives a module's
  interface (the toplevel's `#show_module`), so the model looks before it
  writes. The type checker is the contract between the model and the
  system's interfaces;
- `build_ocaml` (2026-11-18): the same compilation into a file the agent
  names (`/disk/life.byte`, its source kept beside it), not run. For
  programs that keep running: a window (`Gfx`, `Display`, `Gui`) or a
  service is started with `run_command "PROG &"`; a program for the
  terminal is the user's to run, since `run_command` keeps the output. The
  system prompt tells the agent how a window is made (`Gui.run ~tick`,
  `Gfx`) and the terminal's escape sequences and key mode;
- every request of the typed services it is given (`-s net,llm`; `net` by
  default), from their descriptions (`Tools`).

What changes things (a command, a write, a request not `safe`) is shown
and done only once confirmed: y, n, or a (yes to all for this run); `-y`
confirms everything. A refusal goes back to the model as the tool's
error. The process has no privilege: it reaches what the user's programs
reach, and the services know it as itself (`Ipc.caller`).

The event recorder runs meanwhile, and its file (`/tmp/agent.trc`, `-t`)
shows, with `trace calls`, the agent's calls to llmd, llmd's to netd (the
TLS connection to the provider), and the commands' own calls, nested.
llmd asks Claude to cache the prompt (`cache_control`, automatic): in a
loop, each request repeats the previous one and adds to it.

`Agent` tells what happens through events (`Task`, `Said`, `Action`,
`Result`, `Note`) and asks through a function (`Yes`, `No`, `All`): the
command prints them and reads a key, the window draws them and waits
for a button. A session keeps its conversation: the next task is a
follow-up ("and now...").

## Pictures, and what a model can do (2026-12-05, mynos-hhmr.1, .2)

The first step of the distributed agents (epic mynos-hhmr: a robot's
camera, a screenshot, a photo given to a model) needs pictures in llm/1,
and a way for a program to know which model takes them.

- **A block `Image { media; data }`**, case 4 of the blocks, appended:
  the protocol stays `llm/1`, and a program built against the old `Llm`
  still speaks it (only a reply with a picture would be new to it, and
  models answer in text). PNG, JPEG, GIF, WebP, the types both APIs take;
  `Llm.image_type` tells them from the first bytes.
- **A tool's pictures**: an `Image` right after a `Tool_result` is that
  result's, not a new case of `Tool_result` (whose content is a string:
  changing it would change its codec). Claude's API takes it inside the
  `tool_result`, as a list of blocks; Chat Completions' tool messages are
  text only, so llmd puts the pictures in a user message after the
  tool's, introduced by a line naming the call.
- **`Models`** (request 2, safe): each profile with what its model can
  do: images, tools, context, `max_tokens`, prices in and out. A new
  request rather than a wider `Profiles`, whose reply's type would have
  changed for every installed program. The configuration says it
  (`LLM_<NAME>_IMAGES`, `_TOOLS`, `_CONTEXT`, `_PRICE_IN`, `_PRICE_OUT`):
  the APIs do not tell it reliably, and Ollama's models differ one from
  another. By default Claude's models see (all of them do), the others
  do not, and every model calls tools. `Llm.cost` turns an answer's
  tokens into a price.
- **The cache, counted and priced apart** (mynos-xz8z, 2026-12-08):
  Claude's API says, of a request's tokens in, those read from its
  cache and those written to it, and prices them apart: a read is 0.05
  of the price in on Opus 5.5 (0.1 on most models, 0.025 on Fable 5.2),
  a write 1.25 (a 5-minute entry). llmd added them to `input_tokens`
  priced as tokens in. Now each profile has `_PRICE_CACHE_READ` and
  `_PRICE_CACHE_WRITE` (by default `_PRICE_IN`: the old count), llmd
  keeps the day's reads and writes (`llm.usage`'s lines have two more
  numbers) and prices its limits with them; requests 5 and 6,
  `billed_chat` and `billed_chat_for`, answer with the bill (reads,
  writes, cost), new requests rather than a wider `chat`, whose reply
  installed programs read (`Llm.billed` falls back to `chat` with an
  older llmd). `answer`'s `input_tokens` stays the whole prompt. The
  system prompt is sent as a block marked for the cache too: tools and
  system prompt, rendered first, are then a prefix of their own, shared
  by every conversation that has them, where the one mark at the end
  of the prompt made each conversation's entry its own.
- **Refused, never dropped**: a picture for a profile that does not see,
  a type other than the four, tools for a model without them: the call's
  error says which line of the configuration decides. A model that
  silently lost its picture would answer about nothing.
- **Pictures made smaller** (mynos-hhmr.3): the picture service, imaged
  (C), encodes too, with stb_image_write beside its stb_image: `encode`
  (pixels to PNG or JPEG) and `recode` (a picture no larger than a side,
  encoded again), requests 2 and 3 of `image/1` (`Images.encode`,
  `Images.recode`). In imaged rather than in OCaml: a deflate and a JPEG
  encoder are there in one header, they run as fast as C where pictures
  are large, and a picture from outside is decoded in a process of its
  own. The PNG writers of before (`packages/retro/png.ml`, screenshot's)
  store their blocks uncompressed: 2.3 MB for a screen of 1024 x 768.
- Tests: the fake provider checks the pictures' shapes in both APIs (the
  Base64, the type, where they are) and says what it got (`[image/png
  22]`); the network test asks with a picture and with a tool's, per
  API, and is refused for a profile of text.

## The owner's limits (2026-12-05, mynos-hhmr.5)

What a machine's owner lends to the others when llmd is shared (the
distributed agents' pool, mynos-hhmr): a ceiling, per profile and in
all, that no caller can raise.

- **Per day, UTC**: `LLM_<NAME>_DAY_TOKENS` (in and out together),
  `LLM_<NAME>_DAY_COST` (from the profile's prices), `LLM_DAY_COST` (all
  the profiles' cost). A request is refused once a limit is reached, with
  the line that sets it; an answer that starts below may end above, by
  one answer: llmd cannot know an answer's size before it comes.
- **Counted in `llm.usage`**, beside the configuration (`DAY PROFILE IN
  OUT` lines), written after every answer: a restart does not give the
  day back. On a read-only disk (the tests' RAM disk), in memory only.
  Tokens are kept, not money: the cost is worked out with the prices of
  now.
- **`Usage`** (request 3, safe): today's lines, all the profiles first;
  `llm -u`.
- **Per caller, later**: a limit per machine or per task needs to know
  who asks across the bridge (mynos-3vfk.4); the agent's own budget per
  task is mynos-hhmr.6.

**A picture's memory.** Measured with the network test's probe (a
picture of 100 KB to 2 MB, llmd's resident pages): llmd held some 15
bytes for each of a picture's while it asked, and kept them after. Its
copies: the message received, the decoded string, the Base64 as a
string, the JSON escaped into a growing buffer, the HTTP request in
another, the network's message. The Base64 is now written once, straight
into the body, where the JSON has a mark for it, and `Http` sizes its
buffer for the body: about 9 bytes for each. After a request of more
than 64 KB llmd compacts its heap (`Gc.compact`), and gives the pages
back: 2 780 pages during a picture of 1 MB, 590 a second after. A picture
of 2 MB still does not fit the 48 MB test machine; the agent makes
pictures smaller first (`Images.recode`, at most 1568 pixels a side).

## Claude Opus 5.6 the default (2026-12-22)

The owner's decision: from 2026-12-22 MyNOS's Claude profile is Claude
Opus 5.6 (`claude-opus-5-6`), in `llm.env.example` and the manual;
Claude Haiku 5.5 stays the small one. Same prices as Opus 5.5 (4 and 20
dollars a million tokens, cache reads 0.2), the same 1M context and
128K tokens out. The model is a line of `llm.env`, never in the code:
each `llm.env` (the owner's, a disk's `/etc/secrets/llm.env`) changes
`LLM_CLAUDE_MODEL` itself.

`llmd` needed no change. What Opus 5.6 changes, checked against it:

- **30-day data retention.** Opus 5.6 is refused (400) to an
  organization with zero data retention; the owner's has the normal one.
  Under ZDR, `claude-opus-5-5` is the model to keep.
- **Schemas.** A structured output or a `strict` tool that never matches
  its schema now ends with `stop_reason` `schema_enforcement_failed`.
  `llmd` sends neither (`output_config` carries only `effort`, tools
  have no `strict`); such a stop would come back as `Other`.
- **Thinking blocks and the history.** Opus 5.6 refuses (400) a thinking
  block sent back after an edit to `system`, the tools or an earlier
  message, on every account. `llmd` returns the blocks it does not know
  (thinking, empty ones included) as `Opaque` and sends them back
  unchanged; an agent's loop (`Agent`) keeps its system prompt and tools
  for the whole task and only appends to its messages. A program that
  edits a conversation it sends again starts a new one instead.
- **Effort.** Its default is `medium`, and its levels are not Opus
  5.5's: the example sets `medium` explicitly. `FALLBACKS=default`
  falls back to `claude-opus-5-5`, `claude-opus-5` or `claude-opus-4-8`.
- **Not used by `llmd`:** fast mode, `computer_20251124`, more than 128K
  tokens out, streaming (thinking summaries no longer stream as they are
  written, and `llmd` does not stream).

## Not now

- **Streaming**, documents.
- **Costs**: `answer` reports tokens, `Models` prices, `Usage` the day's;
  llmd's daily limits are the owner's (mynos-hhmr.5), a task's budget the
  agent's (`-b`, `-c`, mynos-hhmr.6); none yet per caller across machines
  (mynos-3vfk.4).
- **Who may ask**: every process may use `llmd`. With users, a profile can
  be restricted to some.
