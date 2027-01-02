# Claude Code on MyNOS (mynos-n1kt.4): BusyBox's commands for bash, after
# the system's own. The package installs bin/busybox alone (busybox ls);
# here each command is a file "#!!/usr/local/bin/busybox NAME" (MyNOS runs
# it as busybox NAME ARGS...), in a folder at the END of PATH, so a command
# of the system's or of a package comes first. tar -z finds gzip so.
# Installed as ~/.claude/busybox-path.sh: ~/.bashrc sources it (bash
# itself), and Claude Code runs it before each command of its Bash tool
# (CLAUDE_ENV_FILE, claude-code.sh): from ~/.bashrc it keeps aliases and
# functions only, not PATH.
bb=/usr/local/bin/busybox d=$HOME/.claude/busybox-bin
if [ -x "$bb" ] && [ ! -f "$d/.made" ]; then
  "$bb" mkdir -p "$d"   # (mkdir: sh's own on MyNOS, not a program)
  for a in $("$bb" --list); do
    [ "$a" = busybox ] || printf '#!!%s %s\n' "$bb" "$a" > "$d/$a"
  done
  : > "$d/.made"
fi
case ":$PATH:" in *":$d:"*) ;; *) [ -d "$d" ] && PATH=$PATH:$d ;; esac
unset bb d
