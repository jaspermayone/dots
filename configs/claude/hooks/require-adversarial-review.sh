#!/usr/bin/env bash
# PreToolUse hook: block the opening of a pull request until the
# adversarial-review skill has run on the branch. The skill writes the marker
# file. The hook gates two paths: `gh pr create` in Bash, and T3 Code's own
# mcp__t3-code__pull_request_create tool, which runs no shell. settings.json
# registers the hook for the Bash tool and for that tool.
#
# Not gated here: a merge. This hook answers one question, "has the review run
# on this branch", and a merge needs the commit, not the branch: the branch can
# move after the review. `shell-guard.py pr-merge` gates merges on both paths
# and reads the same marker folder for the commit. The conditions that need the
# network, CI green and the branch up to date with its base, stay in the
# autoMode rules in settings.json, which a thread in full access never runs.
#
# What this gate is, and is not. The marker is a plain file that the skill
# writes, with no gate of its own, so the gate covers the honest path: it stops
# an agent that forgot the review, not one that decides to write a marker and
# merge. Treat it as the reminder it is. Issue #113 tracks the rest of that
# list: a push straight to the default branch, a raw API call, and the browser
# tools, none of which name `gh` for a hook to read.
#
# The Executor tools reach the GitHub API with no shell and no t3 tool, so
# this hook never sees them. They are gated instead by `shell-guard.py
# executor`, which refuses GitHub through Executor and sends the work to `gh`,
# where this gate applies again.
#
# The two paths fail in opposite directions on purpose. `gh pr create --repo`
# can run from a directory that is no checkout, so the Bash path allows what
# it cannot resolve. The T3 tool always pushes the thread's branch, so on that
# path a repo or branch the hook cannot resolve is a deny: an early allow
# there would miss the one call this hook exists to stop.
set -euo pipefail

input=$(cat)
tool=$(jq -r '.tool_name // ""' <<<"$input")
cmd=$(jq -r '.tool_input.command // ""' <<<"$input")
cwd=$(jq -r '.cwd // ""' <<<"$input")
head=""

mcp=""
if [[ $tool == "mcp__t3-code__pull_request_create" ]]; then
  mcp=1
  # The tool pushes the thread's branch, or `head` when the thread works in
  # another worktree. The hook sees the cwd, which `cd` in an earlier Bash
  # call can move to another worktree, so the cwd's branch is not proof of the
  # branch that is pushed. `head` is, so the hook asks for it.
  head=$(jq -r '.tool_input.head // ""' <<<"$input")
  env_id=$(jq -r '.tool_input.environmentId // ""' <<<"$input")
  dir=$cwd

  # With environmentId the push and the PR happen on another machine, whose
  # markers this hook cannot read. A marker here would say nothing about the
  # branch that is pushed there.
  if [[ -n $env_id ]]; then
    jq -n '{
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "deny",
        permissionDecisionReason: "This call opens the pull request in another environment, and the hook cannot read that machine'"'"'s adversarial-review markers. Run the adversarial-review skill in that environment and open the pull request from there. If you meant this machine, leave environmentId out."
      }
    }'
    exit 0
  fi

  # Without head the hook would answer for the branch of the working
  # directory, which an earlier `cd` can move away from the branch the tool
  # pushes: the review of one branch would open a pull request for another.
  if [[ -z $head ]]; then
    jq -n '{
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "deny",
        permissionDecisionReason: "Pass head with the name of the branch this pull request opens, so the gate checks the branch that is pushed. Without it the hook reads the branch of the working directory, which is not always the same branch."
      }
    }'
    exit 0
  fi
else
  # Only gate PR creation. shell-guard.py finds `gh pr create` at a command
  # position (also inside `sh -c`, `$(...)` or a heredoc fed to a shell), and
  # not in quoted text or a heredoc that is only data.
  guard="$(dirname "${BASH_SOURCE[0]}")/shell-guard.py"
  if [[ -f $guard ]] && command -v python3 >/dev/null 2>&1; then
    # stdout is this hook's own decision channel, and has-pr-create answers
    # with its exit code, so anything it prints is dropped.
    python3 "$guard" has-pr-create <<<"$input" >/dev/null || exit 0
  else
    grep -Eq '(^|[;&|(`[:space:]])gh[[:space:]]+pr[[:space:]]+create([[:space:]]|$)' <<<"$cmd" || exit 0
  fi

  # Follow a leading `cd <dir> &&`, the usual way a command targets another repo.
  if [[ $cmd =~ ^[[:space:]]*cd[[:space:]]+([^;&|[:space:]]+)[[:space:]]*\&\& ]]; then
    dir=${BASH_REMATCH[1]}
    dir=${dir/#\~/$HOME}
    [[ $dir == /* ]] || dir="$cwd/$dir"
  else
    dir=$cwd
  fi
fi

unresolved() { # reason, remedy
  [[ -n $mcp ]] || exit 0 # Bash path: `gh pr create --repo` from elsewhere is fine.
  jq -n --arg why "$1" --arg how "$2" --arg dir "$dir" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: ("The adversarial-review gate cannot check this pull request: \($why) (cwd \($dir)). This tool pushes a branch of its own, so the hook denies what it cannot resolve. \($how)")
    }
  }'
  exit 0
}

# `git -C ""` is a no-op, so without this the hook would read its own process
# directory and answer for a branch that has nothing to do with the call.
[[ -n $dir ]] || unresolved "the call carries no working directory" \
  "Run the tool from the checkout that holds the branch."
common=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) ||
  unresolved "the working directory is no git checkout" \
    "Run the tool from the checkout that holds the branch. head does not help here: the hook looks the branch up in that checkout."
branch=$head
[[ -n $branch ]] || branch=$(git -C "$dir" branch --show-current 2>/dev/null)
[[ -n $branch ]] || unresolved "the checkout has no current branch, for example a detached HEAD" \
  "Check out the branch, or pass head with its name."

marker="$common/adversarial-review/${branch//\//__}"
[[ -f $marker ]] && exit 0

jq -n --arg branch "$branch" --arg marker "$marker" '{
  hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "deny",
    permissionDecisionReason: ("No adversarial review has run on branch \($branch). Run the adversarial-review skill on this branch first, fix or report what it finds, then open the pull request again. The skill writes \($marker) when it finishes. If the user explicitly said to skip the review, write that file with the content \"skipped\" and retry.")
  }
}'
