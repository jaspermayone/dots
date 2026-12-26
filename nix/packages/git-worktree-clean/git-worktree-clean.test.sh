#!/usr/bin/env bash
# Tests for git-worktree-clean.sh. Run: bash nix/packages/git-worktree-clean/git-worktree-clean.test.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT="$SCRIPT_DIR/git-worktree-clean.sh"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
CASE=0
OUT=""

ok() { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
check() { # description, command...
  local d="$1"
  shift
  if "$@"; then ok "$d"; else bad "$d"; fi
}
dir_exists() { [ -d "$1" ]; }
dir_missing() { [ ! -d "$1" ]; }
has_branch() { git -C "$REPO" show-ref --verify --quiet "refs/heads/$1"; }
no_branch() { ! has_branch "$1"; }
out_has() { printf '%s\n' "$OUT" | grep -qF -- "$1"; }

# Create a fresh origin and clone in a new directory. Sets REPO.
new_repo() {
  CASE=$((CASE + 1))
  local root="$TMP/case$CASE"
  mkdir -p "$root"
  git init -q --bare -b main "$root/origin.git"
  git clone -q "$root/origin.git" "$root/my repo" 2>/dev/null
  REPO="$root/my repo"
  git -C "$REPO" checkout -q -b main
  echo base >"$REPO/base.txt"
  git -C "$REPO" add base.txt
  git -C "$REPO" commit -q -m base
  git -C "$REPO" push -q origin main
  git -C "$REPO" fetch -q origin
}

# Add a branch with one commit and a worktree for it. $1 name.
add_wt() {
  git -C "$REPO" worktree add -q "$REPO/../wt $1" -b "$1" main
  echo "$1" >"$REPO/../wt $1/$1.txt"
  git -C "$REPO/../wt $1" add "$1.txt"
  git -C "$REPO/../wt $1" commit -q -m "$1"
}

# Merge branch $1 into main and push.
merge_into_main() {
  git -C "$REPO" merge -q --no-ff -m "merge $1" "$1"
  git -C "$REPO" push -q origin main
}

run() { # args...
  OUT="$(cd "$REPO" && bash "$SUT" "$@" 2>&1)" || {
    echo "$OUT"
    return 1
  }
}

# 1. merged clean worktree removed (and branch deleted)
new_repo
add_wt finished
merge_into_main finished
run --yes
WT="$REPO/../wt finished"
check "merged clean worktree is removed" dir_missing "$WT"
check "merged branch is deleted" no_branch finished

# 2. unmerged worktree kept
new_repo
add_wt wip
run --yes
check "unmerged worktree is kept" dir_exists "$REPO/../wt wip"
check "unmerged branch is kept" has_branch wip

# 3. merged but dirty worktree kept
new_repo
add_wt dirty
merge_into_main dirty
echo more >"$REPO/../wt dirty/untracked.txt"
run --yes
check "dirty worktree is kept" dir_exists "$REPO/../wt dirty"
check "dirty branch is kept" has_branch dirty
check "dirty worktree is reported" out_has "has changes"

# 4. detached worktree skipped
new_repo
git -C "$REPO" worktree add -q --detach "$REPO/../wt detached" main
run --yes
check "detached worktree is skipped" dir_exists "$REPO/../wt detached"
check "detached worktree is reported" out_has "detached HEAD"

# 5. dry run removes nothing
new_repo
add_wt dry
merge_into_main dry
run
check "dry run keeps worktree" dir_exists "$REPO/../wt dry"
check "dry run keeps branch" has_branch dry
check "dry run prints plan" out_has "would remove worktree"

# 6. --keep-branches
new_repo
add_wt keepme
merge_into_main keepme
run --yes --keep-branches
check "--keep-branches removes worktree" dir_missing "$REPO/../wt keepme"
check "--keep-branches keeps branch" has_branch keepme

# 7. locked worktree skipped
new_repo
add_wt locked1
merge_into_main locked1
git -C "$REPO" worktree lock "$REPO/../wt locked1"
run --yes
check "locked worktree is kept" dir_exists "$REPO/../wt locked1"
git -C "$REPO" worktree unlock "$REPO/../wt locked1"

# 7b. new worktree with no commits kept
new_repo
git -C "$REPO" worktree add -q "$REPO/../wt fresh" -b fresh main
run --yes
check "new worktree with no commits is kept" dir_exists "$REPO/../wt fresh"
check "new branch with no commits is kept" has_branch fresh
check "new worktree is reported" out_has "no commits since it was created"

# 8. --branches mode
new_repo
git -C "$REPO" branch merged-nowt main
git -C "$REPO" checkout -q -b cur main
echo cur >"$REPO/cur.txt"
git -C "$REPO" add cur.txt
git -C "$REPO" commit -q -m cur
git -C "$REPO" checkout -q main
git -C "$REPO" merge -q --no-ff -m "merge cur" cur
git -C "$REPO" push -q origin main
git -C "$REPO" checkout -q cur # current branch is merged but must be kept
git -C "$REPO" branch open-work main
git -C "$REPO" checkout -q open-work
echo w >"$REPO/w.txt"
git -C "$REPO" add w.txt
git -C "$REPO" commit -q -m w
git -C "$REPO" checkout -q cur
run --yes --branches
check "--branches deletes merged branch without worktree" no_branch merged-nowt
check "--branches keeps current branch" has_branch cur
check "--branches keeps base branch" has_branch main
check "--branches keeps unmerged branch" has_branch open-work
# without --branches the branch-only branch stays
new_repo
git -C "$REPO" branch merged-nowt main
run --yes
check "branch-only branch kept without --branches" has_branch merged-nowt

# 9. --cherry detects a rebase merge
new_repo
add_wt reb
git -C "$REPO" checkout -q main
echo other >"$REPO/other.txt"
git -C "$REPO" add other.txt
git -C "$REPO" commit -q -m other
git -C "$REPO" cherry-pick reb >/dev/null # same patch, new commit id
git -C "$REPO" push -q origin main
run --yes
check "rebase merge is kept without --cherry" dir_exists "$REPO/../wt reb"
run --cherry
check "--cherry dry run explains" out_has "git cherry"
check "--cherry dry run keeps worktree" dir_exists "$REPO/../wt reb"
run --yes --cherry
check "--cherry removes rebased worktree" dir_missing "$REPO/../wt reb"
check "--cherry deletes branch with -D" no_branch reb

# 10. --base and --no-fetch
new_repo
add_wt custom
merge_into_main custom
run --yes --no-fetch --base origin/main
check "--base and --no-fetch work" dir_missing "$REPO/../wt custom"
if (cd "$REPO" && bash "$SUT" --base nope --no-fetch >/dev/null 2>&1); then
  bad "bad --base fails"
else
  ok "bad --base fails"
fi

# 11. branch.<name>.deleteMerged=false opt-out
new_repo
add_wt pinned
merge_into_main pinned
git -C "$REPO" branch pinned-nowt main
git -C "$REPO" branch free-nowt main
git -C "$REPO" config branch.pinned.deleteMerged false
git -C "$REPO" config branch.pinned-nowt.deleteMerged false
run --yes --branches
check "deleteMerged=false keeps worktree" dir_exists "$REPO/../wt pinned"
check "deleteMerged=false keeps worktree branch" has_branch pinned
check "deleteMerged=false keeps branch-only branch" has_branch pinned-nowt
check "branch without opt-out is still deleted" no_branch free-nowt

# 12. help
OUT="$(bash "$SUT" --help)"
check "--help prints usage" out_has "Usage: git worktree-clean"
check "--help mentions deleteMerged" out_has "deleteMerged"
check "--help mentions squash" out_has "Squash merges are NOT detected"

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" -eq 0 ]
