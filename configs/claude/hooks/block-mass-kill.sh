#!/usr/bin/env bash
# PreToolUse hook (Bash): block commands that can signal processes by name or
# by group. On 2026-10-25 an agent ran `pkill -f "cat" -P $$`. BSD pkill stops
# reading options at the first pattern, so `-P $$` became more patterns and
# every "/Applications/..." process (which contains "cat") got SIGTERM.
set -euo pipefail

input=$(cat)
cmd=$(jq -r '.tool_input.command // ""' <<<"$input")

# A command word: start of string, or after a separator, a subshell, a pipe,
# `sudo`, `xargs`, `command`, `exec`, or a path such as /usr/bin/.
pre='(^|[;&|(`{!]|\$\(|[[:space:]])'
post='([[:space:]]|$|[;&|)`])'

deny() {
  jq -n --arg why "$1" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: ("Blocked: \($why) Commands that signal processes by name, by pattern or by group are never allowed, because one bad pattern quits every app on the Mac. Find the exact process first (`pgrep -l <exact-name>` or `ps -axo pid,command | grep <specific-path>`), check the list, then run `kill <pid> ...` with those PIDs. If you started the process yourself, kill the PID you saved or use the background task tools. If the user really needs this command, tell them to run it themselves with `!`.")
    }
  }'
  exit 0
}

# pkill and killall pick targets by name or pattern.
if grep -Eq "${pre}([^[:space:];&|]*/)?(pkill|killall)${post}" <<<"$cmd"; then
  deny "pkill and killall select processes by pattern."
fi

# pgrep -f output fed to kill has the same pattern problem.
if grep -Eq "${pre}([^[:space:];&|]*/)?pgrep[[:space:]][^;&|]*-[[:alnum:]]*f" <<<"$cmd" &&
  grep -Eq "${pre}([^[:space:];&|]*/)?kill${post}" <<<"$cmd"; then
  deny "pgrep -f output passed to kill selects processes by pattern."
fi

# kill with -1 (every process), 0 (own group), 1 (launchd) or -PGID (a group).
while read -r seg; do
  [[ -n $seg ]] || continue
  read -ra words <<<"$seg"
  operands=()
  i=1
  if [[ ${words[1]-} == -s || ${words[1]-} == -n ]]; then
    i=3
  elif [[ ${words[1]-} == -- ]]; then
    i=2
  elif [[ ${words[1]-} == -* ]]; then
    # First option is the signal (-9, -TERM, -s9). A following -- ends options.
    i=2
    [[ ${words[2]-} == -- ]] && i=3
  fi
  for ((; i < ${#words[@]}; i++)); do
    operands+=("${words[i]}")
  done
  for op in "${operands[@]}"; do
    op=${op//[\"\']/}
    if [[ $op =~ ^-[0-9]+$ || $op == 0 || $op == 1 ]]; then
      deny "kill $op targets every process, a process group or launchd."
    fi
  done
done < <(grep -oE "${pre}([^[:space:];&|]*/)?kill([[:space:]]+[^;&|)\`]*)?" <<<"$cmd" |
  sed -E 's/^[;&|(`{![:space:]$]*([^[:space:];&|]*\/)?//')

# Logout, restart and shutdown.
# Only at a command position, so `grep reboot docs/` still runs.
cmdpos='(^|[;&|(`{!]|\$\()[[:space:]]*(sudo[[:space:]]+)?'
if grep -Eq "${cmdpos}([^[:space:];&|]*/)?(shutdown|reboot|halt)${post}" <<<"$cmd" ||
  grep -Eq "${cmdpos}launchctl[[:space:]]+(reboot|bootout[[:space:]]+(gui|user|login)/)" <<<"$cmd"; then
  deny "this command restarts, shuts down or logs out the Mac."
fi

exit 0
