# MyNOS BASIC: the manual

The manual of MyNOS BASIC, in the manner of the home computers' BASIC
manuals: a tutorial to read at the machine, from the first `PRINT` to a
small game; a reference of every statement, command and function; and
appendices to keep at hand.

The language's decisions, and why they were taken, are in
`doc/decisions/basic.md`; this manual says how to use it. Its examples
are tests: each ```` ```basic ```` block followed by an
```` ```output ```` block is run, and what it prints must be the
output; a ```` ```session ```` block is a dialogue at `Ready.` (the
lines you type begin with `> `, which does not show on the screen); a
```` ```basic ```` block without output must at least be a correct
program. `tests/basic/host.sh` runs them on the host, and the suite in
MyNOS (`basic --test`).

What phase 3 brings (`ASK$`, `HTTP$`, `LOAD "http://…"`, `SERVICES`,
`CALL`, `TRACE ON`, `EXPLAIN`, `LISTING`) is not here yet: it will be
added when it works.

## Contents

**Part I — Learning MyNOS BASIC**

1. [Meeting the machine](01-meeting.md)
2. [Your first programs](02-programs.md)
3. [Numbers](03-numbers.md)
4. [Text](04-text.md)
5. [Deciding and repeating](05-flow.md)
6. [Lists and dictionaries](06-structures.md)
7. [Procedures](07-procedures.md)
8. [Colours and graphics](08-graphics.md)
9. [Sound and music](09-sound.md)
10. [Keys, time and a game](10-games.md)

**Part II — Reference**

11. [Statements and commands](11-statements.md)
12. [Functions](12-functions.md)
13. [Operators](13-operators.md)

**Appendices**

- A. [Error messages](appendix-a-errors.md)
- B. [Keys and characters](appendix-b-keys.md)
- C. [The palette](appendix-c-palette.md)
- D. [For those who knew the old machines](appendix-d-old-machines.md)
- E. [The command `basic`](appendix-e-command.md)
