#!/usr/bin/env bash
# UserPromptSubmit hook: give an unnamed session a short kebab-case name from
# the work in its prompt, such as `infra-auto-name-sessions`. Without a name,
# every session in one repo shows as `<dir>-<2 chars>` in ListAgents, the agent
# view and Remote Control, and they are easy to mix up. The name is the same
# custom title that /rename sets, so SendMessage can address it.
#
# A name that already exists (from --name, /rename or an earlier run of this
# hook) is never replaced. Prompts that are too short to describe work ("yes",
# "go on", slash commands) are skipped, so the next real prompt names it.
set -uo pipefail

# The nested `claude -p` below turns hooks off with disableAllHooks. This guard
# stops a loop if that ever fails.
[[ -n "${CLAUDE_AUTO_NAME_CHILD:-}" ]] && exit 0

input=$(cat)
title=$(jq -r '.session_title // ""' <<<"$input")
[[ -n "$title" ]] && exit 0

prompt=$(jq -r '.prompt // ""' <<<"$input")
[[ "$prompt" == /* ]] && exit 0
words=$(wc -w <<<"$prompt" | tr -d ' ')
((words < 4)) && exit 0

cwd=$(jq -r '.cwd // ""' <<<"$input")
dir=$(basename "${cwd:-$PWD}" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed 's/^-//;s/-$//')

slugify() {
  tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed 's/^-*//;s/-*$//' | cut -c1-40 | sed 's/-*$//'
}

# Ask a small model for 2 to 4 words that say what the work is.
ask="Name this coding task in 2 to 4 lowercase words joined by hyphens, such as fix-dns-sync or add-grafana-alerts. Say what the work is, not the tools. Reply with the name only.

Task:
$(head -c 2000 <<<"$prompt")"
# Not --bare: it reads only ANTHROPIC_API_KEY, never the OAuth sign-in.
# --strict-mcp-config skips every MCP server, which cuts the call from about
# 4.6 s to about 1 s (measured 2026-12-15).
name=$(CLAUDE_AUTO_NAME_CHILD=1 timeout 15 claude -p --model haiku \
  --no-session-persistence --strict-mcp-config \
  --settings '{"disableAllHooks":true}' --tools "" -- "$ask" 2>/dev/null |
  head -n1 | slugify)

# Fallback when the model call fails: the first content words of the prompt.
if [[ -z "$name" ]]; then
  stop=' a an the i we you it to of in on for and or but is are be can could would should please want need lets let me my our this that with so do does how what why there just also '
  name=$(tr -cs '[:alnum:]' '\n' <<<"$prompt" | tr '[:upper:]' '[:lower:]' |
    while read -r w; do [[ -n "$w" && "$stop" != *" $w "* ]] && echo "$w"; done |
    head -n4 | paste -sd- - | slugify)
fi
[[ -z "$name" ]] && exit 0

# Prefix the repo, so names from different repos do not collide.
[[ -n "$dir" && "$name" != "$dir"-* ]] && name="$dir-$name"

jq -n --arg t "$name" '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", sessionTitle: $t}}'
