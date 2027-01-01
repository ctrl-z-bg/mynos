# Claude Code on MyNOS (mynos-n1kt.5): its launcher, as ~/claude.sh; run
# it with bash: bash claude.sh, bash claude.sh -p "a question". The binary
# is ~/claude (Anthropic's, as downloaded); the account a token from
# `claude setup-token` in ~/.claude/token (yours alone), or ANTHROPIC_API_KEY.
export DISABLE_AUTOUPDATER=1                       # (it would put another binary in this one's place)
export CLAUDE_CODE_SHELL=/usr/local/bin/bash       # (the Bash tool's shell, not guessed)
export CLAUDE_ENV_FILE=$HOME/.claude/busybox-path.sh   # (run before each Bash command: PATH)
[ -f "$CLAUDE_ENV_FILE" ] && . "$CLAUDE_ENV_FILE"
[ -z "${ANTHROPIC_API_KEY:-}" ] && [ -f "$HOME/.claude/token" ] && export CLAUDE_CODE_OAUTH_TOKEN=$(< "$HOME/.claude/token")
exec "$HOME/claude" "$@"
