# Talos

Talos installs and runs Claude Code, the coding agent by Anthropic, on MyNOS
for x86-64: `talos` in a Terminal opens Claude Code's full screen;
`talos -p "a question"` answers once. Its arguments are Claude Code's.

Claude Code itself is not in this package. At its first run Talos downloads
its Linux build from npm (version 2.1.358, about 155 MB to download, 320 MB
unpacked), checks it against the SHA-512 npm publishes, and keeps it in
`~/.claude/mynos`. Then, each time, it starts it with:

- bash and BusyBox for its Bash tool, BusyBox's commands after the system's own
  in the PATH (`~/.claude/busybox-path.sh`);
- `~/.claude/CLAUDE.md`, a memory telling it that it runs on MyNOS, not Linux
  (only if you have none: yours is left as it is);
- its updater off: a new version comes with a new Talos (`pkg upgrade`).

## Your account

You sign in with your own account, in Claude Code: `/login` in its full screen
(a link to open in a browser, on any device, and a code to paste back: not
tried on MyNOS yet), or an API key as `ANTHROPIC_API_KEY`. Talos neither
reads nor passes credentials.

## Notes

- x86-64 only for now (AArch64 later).
- The first start asks a text style, shows security notes and asks whether to
  trust the folder. Use the Terminal: the console in text mode has no Unicode.
- Talos is not made nor endorsed by Anthropic. Claude Code is theirs, under
  their terms: https://code.claude.com/docs/en/legal-and-compliance
- `doc/guides/claude-code.md` in MyNOS's sources says the same by hand.
