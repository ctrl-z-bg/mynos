# Claude Code on MyNOS (mynos-n1kt.5): its launcher, as ~/claude.sh; run
# it with bash: bash claude.sh, bash claude.sh -p "a question". The binary
# is ~/claude (Anthropic's, as downloaded). Signing in is Claude Code's
# own: /login in its full screen, or ANTHROPIC_API_KEY set by you.
export DISABLE_AUTOUPDATER=1                       # (it would put another binary in this one's place)
export CLAUDE_CODE_SHELL=/usr/local/bin/bash       # (the Bash tool's shell, not guessed)
export CLAUDE_ENV_FILE=$HOME/.claude/busybox-path.sh   # (run before each Bash command: PATH)
[ -f "$CLAUDE_ENV_FILE" ] && . "$CLAUDE_ENV_FILE"
exec "$HOME/claude" "$@"
