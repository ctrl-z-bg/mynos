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

The examples that need the model are tested with the fake provider of
MyNOS's tests, which answers `echo: ` and the question; those of the
network with a fake server for the hosts of `.test` (`example.test`
also serves what `SHARE` shared; `echo.test` is a machine that `LINK`
reaches, and that sends back what it gets). The drawings are tested
too: the examples have a screen of their own, and `POINT` reads it, so
an example that draws ends by asking the screen what it has.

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
11. [The model, the network and MyNOS](11-2026.md)
12. [A game for two](12-two-players.md)
13. [Two games from the arcades](13-arcade.md)

**Part II — Reference**

14. [Statements and commands](14-statements.md)
15. [Functions](15-functions.md)
16. [Operators](16-operators.md)

**Appendices**

- A. [Error messages](appendix-a-errors.md)
- B. [Keys and characters](appendix-b-keys.md)
- C. [The palette](appendix-c-palette.md)
- D. [For those who knew the old machines](appendix-d-old-machines.md)
- E. [The command `basic`](appendix-e-command.md)
- F. [Index](appendix-f-index.md)
