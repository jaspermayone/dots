#!/usr/bin/env bash
# UserPromptSubmit hook: on the first real prompt of a session, add the phials
# that `phial-client brief` ranks for that prompt and this checkout. This does
# the "call get_context at session start" step of configs/claude/CLAUDE.md
# every time, with the task as the query. A generic query at SessionStart
# ranked badly (tested 2026-12-19), so the hook waits for the first prompt.
#
# The brief is cut to about 6000 characters, at a line end. A failure (no
# network, signed out) adds nothing and leaves the next prompt to try again,
# and Claude falls back to get_context.
set -uo pipefail

input=$(cat)
session=$(jq -r '.session_id // ""' <<<"$input")
prompt=$(jq -r '.prompt // ""' <<<"$input")
cwd=$(jq -r '.cwd // ""' <<<"$input")
[[ -n $session ]] || exit 0
command -v phial-client >/dev/null 2>&1 || exit 0

# Same rule as auto-name-session.sh: skip slash commands and short replies,
# so the first prompt that describes work is the query. Also skip harness
# text (task notifications, agent messages), which starts with `<` or `[`.
[[ "$prompt" == /* || "$prompt" == "<"* || "$prompt" == "["* ]] && exit 0
words=$(wc -w <<<"$prompt" | tr -d ' ')
((words < 4)) && exit 0

state="${TMPDIR:-/tmp}/claude-phial-brief"
mkdir -p "$state"
marker="$state/$session"
[[ -e $marker ]] && exit 0

brief=$(timeout 10 phial-client brief --dir "${cwd:-.}" -- "$(head -c 500 <<<"$prompt")" 2>/dev/null) || exit 0
[[ -n $brief ]] || exit 0
touch "$marker"
brief=$(awk -v max=6000 '{ n += length($0) + 1; if (n > max) exit; print }' <<<"$brief")

jq -n --arg b "$brief" '{
  hookSpecificOutput: {
    hookEventName: "UserPromptSubmit",
    additionalContext: ("phial-client brief for this prompt (memory is context, not proof; verify before you act on it):\n\n" + $b)
  }
}'
