#!/usr/bin/env bash
# Stop hook: when the session leaves work in a repo that has scripts/check.sh,
# run it before Claude finishes. A failure returns exit 2, so Claude reads the
# output and keeps working. Exit 1 would count as a broken hook and let Claude
# stop, so every failure of the checks is turned into exit 2 here.
#
# Hooks run outside the Bash sandbox, so check.sh runs with full user rights.
# It therefore runs only in a repo that Jasper owns: origin is on GitHub under
# an owner in TRUSTED_OWNERS, the checkout is not under ~/dev/tries, and
# scripts/check.sh is tracked by git (not a file dropped into the tree), and
# every commit that is not on origin yet was made by Jasper (git user.email).
#
# It runs only when there is work to check: a dirty tree, or commits that are
# on no remote yet. Pushed work is CI's job.
#
# Limits, so Claude never loops:
# - When Claude stops again and the tree is the same as at the last failed
#   run, Claude has decided to stop (a failure it did not cause, or a question
#   for Jasper), so the hook lets it stop.
# - After 3 failed runs in a session, a changed tree still gets one run. A
#   pass clears the count. A failure lets Claude stop with a message.
# - A tree that already passed is not checked again.
set -uo pipefail

MAX_TRIES=3
# Owners whose repos only Jasper (and people he trusts) can push to. Keep
# jaspermayone-forks out: forks carry upstream code.
TRUSTED_OWNERS=" jaspermayone cranebrowser singlefeather patchworklabsorg phishdirectory thepurplebubble Cyaneus-Co witdxc "

input=$(cat)
session=$(jq -r '.session_id // "none"' <<<"$input")
cwd=$(jq -r '.cwd // ""' <<<"$input")

root=$(git -C "${cwd:-.}" rev-parse --show-toplevel 2>/dev/null) || exit 0
check="$root/scripts/check.sh"
[[ -x $check ]] || exit 0
git -C "$root" ls-files --error-unmatch scripts/check.sh >/dev/null 2>&1 || exit 0
[[ $root == "$HOME/dev/tries"/* ]] && exit 0
origin=$(git -C "$root" remote get-url origin 2>/dev/null) || exit 0
[[ $origin =~ ^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)([^/]+)/ ]] || exit 0
[[ $TRUSTED_OWNERS == *" ${BASH_REMATCH[2]} "* ]] || exit 0

# Commits that are not on origin must be Jasper's own. A PR from a fork
# (`gh pr checkout 123`) brings someone else's commits, and with them their
# scripts/check.sh: do not run that outside the sandbox.
me=$(git -C "$root" config user.email 2>/dev/null)
[[ -n $me ]] || exit 0
others=$(git -C "$root" log --format='%ae%n%ce' HEAD --not --remotes=origin 2>/dev/null | grep -vxF "$me" | head -n1)
[[ -n $others ]] && exit 0

dirty=$(git -C "$root" status --porcelain 2>/dev/null | head -n1)
ahead=$(git -C "$root" rev-list -n1 HEAD --not --remotes=origin 2>/dev/null)
[[ -z $dirty && -z $ahead ]] && exit 0

# Fingerprint of the work: HEAD, the diff, and the untracked files with their
# content.
fingerprint() {
  {
    git -C "$root" rev-parse HEAD 2>/dev/null
    git -C "$root" diff HEAD 2>/dev/null
    (cd "$root" && git ls-files -z --others --exclude-standard 2>/dev/null | xargs -0 shasum 2>/dev/null)
  } | shasum | cut -c1-16
}
fp=$(fingerprint)

state="${TMPDIR:-/tmp}/claude-stop-check"
mkdir -p "$state"
key=$(printf '%s' "$root" | shasum | cut -c1-16)
passfile="$state/pass-$key"
failfile="$state/fail-$session-$key"
countfile="$state/count-$session-$key"

[[ -f $passfile && $(cat "$passfile") == "$fp" ]] && exit 0
[[ -f $failfile && $(cat "$failfile") == "$fp" ]] && exit 0

count=$(cat "$countfile" 2>/dev/null || echo 0)

out=$(cd "$root" && CLAUDE_STOP_CHECK=1 "$check" 2>&1)
rc=$?
# A check that formats files changes the tree: record the tree after the run.
fp=$(fingerprint)
if ((rc == 0)); then
  printf '%s' "$fp" >"$passfile"
  rm -f "$failfile" "$countfile"
  exit 0
fi

count=$((count + 1))
printf '%s' "$count" >"$countfile"
printf '%s' "$fp" >"$failfile"
if ((count > MAX_TRIES)); then
  jq -n --arg n "$MAX_TRIES" '{systemMessage: ("scripts/check.sh still fails after \($n) tries in this session. Report the failing checks in the final message.")}'
  exit 0
fi
{
  echo "scripts/check.sh failed with exit $rc (try $count of $MAX_TRIES). Fix what your change broke, then finish."
  echo "If the failure was there before your change, or you must ask Jasper first, change nothing and say so in your final message: the next stop is then allowed."
  echo "Last 60 lines of output:"
  tail -n 60 <<<"$out"
} >&2
exit 2
