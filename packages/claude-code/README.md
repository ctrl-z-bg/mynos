# Claude Code

Anthropic's Claude Code, the coding agent, on MyNOS for x86-64: `claude` in a
Terminal opens its full screen; `claude -p "a question"` answers once.

Claude Code itself is not in this package. At its first run `claude` downloads
Anthropic's Linux build from npm (version 2.1.358, about 155 MB to download, 320 MB unpacked), checks it
against the SHA-512 npm publishes, and keeps it in `~/.claude/mynos`. Then,
each time, it starts it with:

- bash and BusyBox for its Bash tool, BusyBox's commands after the system's own
  in the PATH (`~/.claude/busybox-path.sh`);
- `~/.claude/CLAUDE.md`, a memory telling it that it runs on MyNOS, not Linux
  (only if you have none: yours is left as it is);
- its updater off: a new version comes with a new package (`pkg upgrade`).

## Your account

Claude Code needs your own account:

- a subscription: on your PC, `claude setup-token` (it logs in with a browser)
  gives a token; put it in `~/.claude/token`, a file only you read;
- or an API key, as `ANTHROPIC_API_KEY`.

## Notes

- x86-64 only for now (AArch64 later).
- The first start asks a text style, shows security notes and asks whether to
  trust the folder. Use the Terminal: the console in text mode has no Unicode.
- `doc/guides/claude-code.md` in MyNOS's sources says the same by hand.
