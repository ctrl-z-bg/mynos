# The link between two machines: mynos-ipc/1

- **Issue:** mynos-r0g0.2 (MyNOS from Python, step 2: from Linux)
- **Date:** 2026-12-28
- **Status:** the protocol as `ipcd` speaks it since December 2026 (nettools 1.2 and
  later), written down, with what lets the two sides be of different versions, new in
  this document (*Abilities*). Why there is a bridge, and what it may do:
  `remote-ipc.md`; whose a call is: `remote-users.md`.

Until now both sides were the same program. From now on one may be a library on Linux,
installed years after or before the MyNOS it calls. This page is what the two agree on;
`tests/ipc/link.py` checks it from outside, with no code of MyNOS's.

## 1. How to get there

`ipcd` listens on TCP 7419 and takes links from 127.0.0.1 only. The caller goes
through the machine's sshd, with a forwarded channel (`direct-tcpip`) to 127.0.0.1:7419:

```
ssh -l ipc -i KEY -W 127.0.0.1:7419 pi400
```

- The user `ipc` has no shell and reaches nothing but this port. Its keys are those of
  `/etc/ipc/peers`, Ed25519 only, written there by `ipc trust`.
- Any other user of that machine's may open the same channel with its own login. Its
  link works, and is nobody's until it proves a key of that file.
- **The host's key is the machine's identity** (section 4): the caller must check it,
  as SSH does, against the one it knows for that machine.

What goes through is a stream of bytes, both ways. Its end is the link's end: there is
no farewell.

## 2. Frames

| Bytes | |
|---|---|
| 4 | length of what follows, big-endian: 5 plus the payload's |
| 1 | kind |
| 4 | channel, big-endian; 0 where a frame is not about one |
| ... | payload |

A length under 5 or over 64 MB is an error: the link ends. (A message over 16 MB does not
reach a 32-bit MyNOS, whose strings end there.) Frames keep their order. Text is UTF-8, not
ended by a zero.

**The connecting side** is the one that opened the link, and calls services; **the accepting
side** has them. The connecting side numbers the channels: from 1, below 2^29, never the same
number twice on a link. (From 2^29 on they are the accepting side's, for the services that the other offers: section 8.)

| Kind | Name | From | Payload |
|---|---|---|---|
| 0 | hello | both, first | `mynos-ipc/1` |
| 1 | open | connecting | a service's name; the channel is the new one |
| 2 | message | both | one message of the channel's, whole |
| 3 | close | both | the channel has ended; from the accepting side, 4 bytes, big-endian: how many of the channel's messages it had taken (none from an `ipcd` of before) |
| 4 | refused | accepting (channel 0: both) | why the channel cannot be; on channel 0, why the link ends |
| 5 | list | connecting | none; the channel is any number not in use, for the answer |
| 6 | listed | accepting | on that number: what is exported (below) |
| 7 | challenge | accepting | 32 random bytes, then its Ed25519 public key, 32 bytes |
| 8 | proof | connecting | its public key, 32 bytes, then the signature, 64 |
| 9 | from | connecting | `PID PROGRAM`: the program there that opened the channel |
| 10 | user | connecting | whose that program is there: `NAME`, or `NAME first` for the machine's first user |
| 11 | can | both, after hello | the side's abilities, words with a space between |
| 12 | proof-ssh | connecting | as 8; the signature is one of `ssh-keygen -Y sign`'s |
| 13 | known | accepting | the name it has for the connecting machine; empty: none proved |
| 14 | offer | connecting | section 8 |
| 15 | offered | accepting | section 8 |
| 16 | ping | both, to who said `ping` | none |
| 17 | pong | both | none: the answer to a ping |

**A kind that is not in this table is ignored, whatever it holds.** So is a frame about a channel
that is not there: the two sides may close it at the same moment.

## 3. A link's life

1. Each side sends **hello** at once, without waiting for the other's, then **can**. The
   accepting side goes on with **challenge**.
2. The connecting side answers with **proof**, or proof-ssh. It may send opens and messages
   before: what needs the proof (a service exported to some machines only; anything, where a
   machine is open) waits for it, and all that comes after waits behind it, in order. After 5
   seconds without a proof the machine counts as unknown.
3. **open**, then **from** and **user**, then messages. No answer comes to an open: a service
   that is not exported is said by **refused**, and one that is not running, or not this
   user's to use, by an error in answer to the first message.
4. **message** carries what goes on a channel between a program and a service on one
   machine, unchanged: for a request, a string (the protocol's name), an integer (the
   request's number), the arguments; for its answer, a result. The wire format is
   `mynos-lib/ocaml/wire.mli`'s; `describe` alone, as a string, asks a service what
   it does. The bridge refuses with an answer of its own, an error, whatever the mode
   does not let through (section 5).
5. A request may wait (a window's next event). The other channels go on: one thread for a
   channel, or none that blocks. Nothing says that each message has one answer.
6. **close** from either side frees the channel. The accepting side sends it when the
   service freed its end. **Many services do so after each answer**: they take one request for a channel
   (`time`, `clipboard`, the file services), others go on for as long as the caller likes. The
   description does not say which. So a message may cross a close on its way, and be given to
   nobody. The number in the close tells: with fewer messages taken than sent, the last ones were not
   delivered, and may be sent again on a new channel. **The number may be too many, never too
   few**: a side counts a message before it gives it to the service, and takes it back only if it could not
   give it; the service may act and close before the side that gave it goes on. With as many, or no number, and no
   answer: it may have been done (7).
7. **The link falls**: every channel has ended. A request that was sent and not answered may
   have been done or not. **Nobody sends it again** by themselves: the program is told.
   The accepting side closes the windows that the link's programs had opened.

The payload of **listed** is a list of triples of strings in the wire format: name, mode (`full`,
`read-only`, `windows`), summary.

## 4. Who is there

**The accepting side** is known by its SSH host key: the connecting side has it from the
pairing, and checks it in the login. The same key is in the challenge. If it is not the one it
knows for that machine, the connecting side sends no proof.

**The connecting side** proves its key to `ipcd` itself, which cannot see who logged in to sshd.
It signs, with the key that the other has in `/etc/ipc/peers`:

```
"mynos-ipc-who/1" + the challenge's 32 random bytes + the challenge's key
```

The other machine's key is in it: a proof given to one machine is worth nothing to another.

- **proof** (8): the Ed25519 signature of those 79 bytes.
- **proof-ssh** (12), only to a side that said `sshsig`: the Ed25519 signature inside what
  `ssh-keygen -Y sign -n mynos-ipc-who -f KEY` makes of those 79 bytes, by SHA-512
  (OpenSSH's PROTOCOL.sshsig; the 64 bytes alone, without its envelope). It is for keys that a program
  does not hold: with a passphrase, in an agent, on a token.

What the machine then says of its programs, **from** and **user**, is its word: who trusts a
machine trusts who administers it (`remote-users.md`).

**No key known for that machine, no proof**, to anybody. Who logs in with a name and a password to a machine it
never paired with has a link that is nobody's: if it signed, that machine could pass on to it a
challenge just had from another one, that one's key and all, and be it there.

**The pairing** is before any link: each machine has the other's key in its peers. How two persons make sure that
the keys are the right ones: section 7.
How the two find each other: datagrams on UDP 7419, whose form `packages/nettools/ipc_disc.ml` has at its
head. The signature in them may be, as in the proof, one of ssh-keygen's, with the namespace
`mynos-ipc-disc`. A machine asks with a datagram of kind `pair` to the other's address; each then has the
other's key, and nothing is trusted until a person has said yes, on each of the two.

## 5. What a side may ask

The accepting side decides, for each request, by its own files; the connecting one cannot
ask for more. What it can expect:

| | |
|---|---|
| a service not in `/etc/ipc/exports` | refused, `not_found: ...` |
| exported to other machines | an error, `not_allowed: ...` |
| `read-only`, and the request changes something | an error, `read_only: ...` |
| `windows` (display/1), and the request is not a window's | an error, `denied: ...` |
| a window's pixels in shared memory (attach, resize) | an error, `invalid: ...`: attach_copy, put and resize_copy are there for this |
| a user who is nobody there | an error, `denied: ...` |

An error's first word, before the colon, is for programs; the rest for a person.

## 6. Versions

**The hello says `mynos-ipc/1`, and goes on saying it.** Every `ipcd` there is ends the link at any
other text; since this document it says why first, by **refused** on channel 0. `mynos-ipc/2` would be a
protocol that a side of today could not follow even in part. It is the last resort.

**What is new is agreed by abilities.** After its hello each side says in **can** which of the things
below it understands. A side uses with the other only what the other has said; one that says nothing, an
`ipcd` from before, has none of them. A word that is not known is ignored. No answer, no
negotiation: each side knows all it needs from one frame.

| Ability | Who says it | What the other may then do |
|---|---|---|
| `sshsig` | accepting | prove the key with proof-ssh |
| `known` | connecting | be sent **known**, once, when the proof has held, failed or not come |
| `offers` | accepting | offer services (section 8) |
| `ping` | both | ping it; and take it for gone if it is silent for 45 s, or takes nothing for 30 |

**What may change** without an ability: a new kind that can be ignored with no harm; a longer text after an
error's first word; words added at the end of **user** and **from** (who reads them takes the first
ones); new services, new requests, new modes.

**What may not**, ever, within `mynos-ipc/1`: the frame's form; what kinds 0 to 10 mean and the order
in section 3; what the proof signs; the answer to a request that is refused being an
error and not a silence. A kind's number is never used again for something else.

**A new kind that needs an answer, or a change to what one does, takes an ability.** Whoever adds one
writes it here first, in both tables, with a check in `tests/ipc/link.py`.

## 7. The pairing's code

*Accepted by Cesare on 2026-12-28 (mynos-cog0), and built: `Ipc_disc.pairing`, `python/mynos/_pair.py`.*

**The six digits of before (nettools 1.23 and earlier) did not stop who stands between the two machines.** They were made from the two public
keys and nothing else, and whoever is in the middle chooses the keys they show: to A one
as if it were B's, to B one as if it were A's. They try pairs until the two screens would show the same digits. Among a
million codes, about a thousand keys for each side are enough: tried on 2026-12-28 with this code, a few
milliseconds. Comparing the digits then proves nothing. (Pairings already made are as good
as the network was at that moment: the weakness is in the pairing, not in the links.)

Six digits are enough if each side is bound to its part before it sees the other's, as in
Bluetooth's numeric comparison. For each pairing a side makes a random number of 32 bytes, `n`, used once:

1. `commit`: its key, and `h = SHA-256("mynos-ipc-pair/1" + key + n)`. Sent when its person types
   `ipc trust`, again every 2 seconds while the pairing lasts. With it goes the `h` of the other's that it
   answers, once one has come.
2. `reveal`: `n`, and the `h` it answers. Sent only by who has sent its commit, has the other's, **and** sees that
   the other's answers its own `h` of this pairing. The other checks it against the commit.
3. The code: `SHA-256("mynos-ipc-pair/1" + key1 + key2 + n1 + n2)`, the smaller key first and each
   number in its key's place; the first three bytes modulo 1 000 000. Both show it, each person says yes.

Who is in the middle has to choose key and number for each side before that side's number is known:
the two codes are the same once in a million, and the persons see the other times. For this to hold:

- one commit for a pairing: another one under that name after the reveal ends it, and is said;
- a pairing that ended, by a no, an error or two minutes, leaves nothing: the next has a new `n`;
- nothing is revealed for a commit that came when nobody had typed `ipc trust` here;
- nor for one of a pairing of before, which cannot answer the `h` of this one. Without this, whoever said no and began again
  at once was taken for another machine (found on a slow one, 2026-12-28): a commit left over was
  answered with our number, and the good one, coming after it, ended the pairing. Until the number is out a newer commit takes
  the place of the one before, whose hash is not heard again.

**The datagrams** are of two new kinds, `commit` (its hash; the hash it answers, or nothing) and `reveal` (the hash it answers; the number), with their fields after those there are, and signed
as those. An `ipcd` of before does not know the kinds, and ignores them.

**With one of before** there is no commit, and nobody can tell it from somebody who hides the commits. So
the six digits are not shown: the two persons compare the **whole fingerprints**, which cannot be forged. The
old side has them already: `ipc trust NAME` prints the other's key there, `ipc peers` its own on the first
line. The new side prints the same two, says that the other is an older version, and asks for both.

A side that asks to pair (`pair`) and has not bound itself after 8 seconds counts as one of before. What a person
was asked about, code or key, is what is written: whatever comes meanwhile.

## 8. Services offered by the connecting side

A program on Linux lends MyNOS a service: a model on a graphics card, a calculation, a
database. In Python, `mynos.serve("visione", Visione(), to=["pi400"])`; on the Pi, `pc/visione`, called as any
other. MyNOS has no login on Linux and is not given one: the calls go back on the link that
Linux opened. *Written, reviewed and built on 2026-12-28; `tests/ipc/pyoffer.py`.*

### Who says yes

**MyNOS does, once for each service**, by the command there is, `ipc import pc visione`, while pc offers it.
`ipc import` then writes `pc visione offered` in `/etc/ipc/imports`, and MyNOS has it again at each start. An offer that nobody
imported registers nothing and is seen by nobody but `ipc peers`, which shows it (`offers: visione`), so that a person knows
what to import. Its program on Linux is told that it waits, and what to type.

- **The name is always `NAME/service`**, and NAME is that of the peers line whose key the link proved. It is
  in no frame. A service's name is letters, digits, `-`, `_` and `.`: it cannot hold a `/` or an `@`. So it takes
  the place of nothing: neither of the system's names, nor of another machine's.
- **A link that proved no key offers nothing**, a person's own login (`user=`) too: there would be no name to put
  before it, and whoever can log in would lend services to that person. The program is told why.
- **Who may call it** is as for an import of today: every user of that MyNOS; a program in a fence, only if its
  profile names it.

**The word `offered` says which kind an import is, and it does not change by itself.** With it, a call goes to a link of
pc's that offers the service, or to nothing: never by ssh, which would knock at pc's own sshd each time its program is off, slowly,
and give an error about something else. Without it, an import is what it always was, by ssh to that machine's own ipcd, and waits for
no offer. So `ipc import` of a service that the machine does not offer at that moment is an import by ssh, as today, even if
the machine is not connected; if it was meant for an offer, `ipc unimport` and again when `ipc peers` shows it (the program on Linux
is told so too). An `ipcd` of before says that it does not understand the line, and leaves it.

### On the link

The accepting side that takes offers says the ability `offers`. To it only:

| Kind | Name | From | Payload |
|---|---|---|---|
| 14 | offer | connecting | the names it offers, all of them, with a space between: it replaces the offer before; empty, none |
| 15 | offered | accepting | for one of the names: `NAME STATE`, and for `no` why |

**offered** comes for each name after each offer, and again when its state changes: `yes`, imported here and
called through this link; `waits`, nobody imported it yet; `no WHY`: not a name, no key proved, or another
program of the same machine offers it now. Of two that offer one name **the last wins**: it is the same machine by
its key, and most often the same program started again, whose old link has not fallen yet. The first **ends its offer**
at that `no`, and does not make it again when it next connects: or the two would take the name from each other for ever.

The accepting side then opens channels, numbered from 2^29 to 2^30 - 1 (they must fit the 31 bits of a 32-bit MyNOS). On these
the roles are exchanged, and nothing else changes: it sends open, from, user, messages, close; the
connecting side sends messages, refused, and close with the number of messages it took (section 3.6).

**Who calls**, as Linux is told it: the machine, by the host's key that ssh checked, not by a word in a frame; the
program and its user, `from` and `user`, which are MyNOS's word, said by ipcd from the kernel's. In Python
`mynos.caller()` gives `machine="pi400"`, `program`, `pid`, `user`; `uid` and `gids` are None: they are numbers of another
machine's.

### What nobody can hold, or fill

- **A call that waits.** ipcd puts no limit of its own: a request may wait by design, on a machine or between two.
  The caller's timeout counts, as for every service, and frees the channel: the close goes to Linux. What must not happen is to wait for a
  machine that is no longer there. So the two sides **ping**: every 15 s with nothing received; 45 s with nothing
  received, and the link has fallen. (ssh's own keep-alive tells Linux; nothing told MyNOS that a PC
  had lost its power.)
- **Answers that nobody asked for.** On these channels an answer is taken only while a request waits for it. One more
  closes the channel, and is dropped. So a program there gives ipcd one message for each request at most; it is
  handed on at once, and never kept.
- **Requests that Linux does not read.** The library keeps 16 messages, or 16 MB, for a channel that its service has
  not taken; at the next one it closes the channel, with the number it took. At most 64 channels on a
  link: an open past them is refused, `busy: ...`.
- **Many calls at once.** ipcd takes 96 at a time towards other machines and 96 from them, over all its links. Who is one more hears
  `busy: ...`; past 32 who are told so together, the others find their channel closed.
- **Who does not listen.** In MyNOS a send waits until its message is taken. The thread that reads a link never sends to
  a program or a service itself: each channel has its line, 64 messages or 16 MB, and a thread that gives them. A
  busy service, a program that does not read its answer, hold their own channel and no other. (Before this they held the link,
  exports and imports alike.)
- **A link that takes nothing** of what ipcd writes for 30 s has fallen, if it said `ping`.
- **The bytes of one message**: 16 MB on these channels, on both sides; a longer one closes the channel.

### The link falls, and comes back

Who waits hears an error, `lost: pc: the connection ended`; the request may have been done, and nobody sends it again. In
Python it is `mynos.Lost`.

**The name stays**, as every import's does while its machine is off, and a call says at once `lost: pc is not
connected`. It does not go away, for two reasons: a name that comes and goes with a cable makes
"not there" and "not now" the same thing for who calls; and while it was free another program could take it, and get what was meant
for pc. `ipc unimport` takes it away.

Linux's program connects again by itself, after 1 second, then 2, 4, up to 30; it offers again, MyNOS has its line in
imports, and the calls go on. No person is needed. It gives up only if it is told that it may not enter (its key
taken out of the peers), and says so.

### In the library

`serve(name, obj, to=["pi400", "casa"])` serves one object on several machines, each with a link of its own. It returns or
raises as `serve` does here; what a machine says (`waits`, `no`) goes to the program's error output, once for each
change, with what to type there. The same methods, annotations and `mynos.caller()` as on MyNOS.

## 9. To come

- **WireGuard** as the way there (mynos-o6qh): nothing here depends on SSH but sections 1 and 4's host key.
