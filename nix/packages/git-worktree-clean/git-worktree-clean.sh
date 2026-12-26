#!/usr/bin/env bash
# git-worktree-clean: remove worktrees and branches that are already merged.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: git worktree-clean [options]

Remove worktrees (and their branches) whose work is already in a base branch.
The default is a dry run. Nothing changes until you pass --yes.

Options:
  --base <ref>     Base ref to test against.
                   Default: origin/main, origin/master, main, master (first found).
  --no-fetch       Do not run "git fetch" first.
  -y, --yes        Remove for real. Without this option the script only prints.
  --keep-branches  Remove worktrees but keep their branches.
  --branches       Also remove merged local branches that have no worktree.
  --cherry         Also count a branch as merged when "git cherry" shows no
                   "+" lines. This finds branches merged by rebase.
  --gh             Also count a branch as merged when "gh pr list --state merged"
                   finds a pull request for it. Needs the gh command.
  -h, --help       Show this help.

A worktree is removed only when all of these are true:
  - It is not the main worktree, not locked, and not on a detached HEAD.
  - Its branch is not the base branch and not the current branch.
  - Its branch is merged into the base ref.
  - "git status --porcelain" in the worktree is empty.

Notes:
  - Merged means the branch tip is an ancestor of the base ref
    (git merge-base --is-ancestor).
  - A worktree is kept when its branch reflog has only the creation entry.
    Such a branch never had a commit, so it is new work, not merged work.
  - Branches found only by --cherry or --gh are deleted with "git branch -D",
    and only with --yes. Plain "git branch -d" refuses them.
  - A branch is always kept when "git config --type=bool
    branch.<name>.deleteMerged" is false. This is the same opt-out that
    "git branch --delete-merged" uses.
  - Squash merges are NOT detected. Use --gh for those.
EOF
}

die() {
  echo "git-worktree-clean: $*" >&2
  exit 1
}

BASE=""
FETCH=1
YES=0
KEEP_BRANCHES=0
BRANCHES_MODE=0
USE_CHERRY=0
USE_GH=0

while [ $# -gt 0 ]; do
  case "$1" in
    --base)
      [ $# -ge 2 ] || die "--base needs a ref"
      BASE="$2"
      shift 2
      ;;
    --base=*)
      BASE="${1#--base=}"
      shift
      ;;
    --no-fetch) FETCH=0; shift ;;
    -y | --yes) YES=1; shift ;;
    --keep-branches) KEEP_BRANCHES=1; shift ;;
    --branches) BRANCHES_MODE=1; shift ;;
    --cherry) USE_CHERRY=1; shift ;;
    --gh) USE_GH=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done

git rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository"

if [ "$USE_GH" -eq 1 ] && ! command -v gh >/dev/null 2>&1; then
  echo "git-worktree-clean: gh not found, ignoring --gh" >&2
  USE_GH=0
fi

if [ "$FETCH" -eq 1 ]; then
  git fetch --quiet || echo "git-worktree-clean: git fetch failed, continuing" >&2
fi

ref_exists() {
  git rev-parse --verify --quiet "$1^{commit}" >/dev/null 2>&1
}

if [ -z "$BASE" ]; then
  for candidate in origin/main origin/master main master; do
    if ref_exists "refs/remotes/$candidate" || ref_exists "refs/heads/$candidate"; then
      BASE="$candidate"
      break
    fi
  done
  [ -n "$BASE" ] || die "no base ref found, use --base <ref>"
else
  ref_exists "$BASE" || die "base ref not found: $BASE"
fi

# Short name of the base branch, for example "main" from "origin/main".
BASE_SHORT="${BASE#origin/}"
BASE_SHORT="${BASE_SHORT#refs/heads/}"
CURRENT_BRANCH="$(git symbolic-ref --short -q HEAD || true)"

if [ "$YES" -eq 1 ]; then
  echo "Base: $BASE (removing)"
else
  echo "Base: $BASE (dry run, pass --yes to remove)"
fi

# True when branch.<name>.deleteMerged is set to false.
opted_out() {
  [ "$(git config --type=bool --get "branch.$1.deleteMerged" 2>/dev/null || echo true)" = "false" ]
}

# True when the branch reflog has only one entry, so the branch never moved.
fresh_branch() {
  local n
  n="$(git reflog show --format=%H "refs/heads/$1" -- 2>/dev/null | wc -l)"
  [ "$((n))" -eq 1 ]
}

# REASON is set by is_merged: ancestor, cherry or gh.
REASON=""
is_merged() {
  local branch="$1" out
  REASON=""
  if git merge-base --is-ancestor "refs/heads/$branch" "$BASE"; then
    REASON="ancestor"
    return 0
  fi
  if [ "$USE_CHERRY" -eq 1 ]; then
    out="$(git cherry "$BASE" "refs/heads/$branch")"
    if ! printf '%s\n' "$out" | grep -q '^+'; then
      REASON="cherry"
      return 0
    fi
  fi
  if [ "$USE_GH" -eq 1 ]; then
    out="$(gh pr list --state merged --head "$branch" --json number --jq length 2>/dev/null || echo 0)"
    if [ "${out:-0}" -gt 0 ]; then
      REASON="gh"
      return 0
    fi
  fi
  return 1
}

reason_text() {
  case "$1" in
    ancestor) echo "merged into $BASE" ;;
    cherry) echo "all commits found in $BASE by git cherry (rebase merge)" ;;
    gh) echo "merged pull request found by gh" ;;
  esac
}

REMOVED=0
WOULD=0
KEPT=0
SEEN_BRANCHES=""

# Delete a branch. $1 branch, $2 reason.
delete_branch() {
  local branch="$1" reason="$2" flag="-d"
  [ "$reason" = "ancestor" ] || flag="-D"
  if [ "$YES" -eq 1 ]; then
    if git branch "$flag" "$branch" >/dev/null 2>&1; then
      echo "  deleted branch $branch (git branch $flag)"
    else
      echo "  could not delete branch $branch (git branch $flag refused), kept" >&2
    fi
  else
    echo "  would delete branch $branch (git branch $flag)"
  fi
}

handle_worktree() {
  local path="$1" branch="$2" detached="$3" locked="$4" bare="$5" first="$6"
  [ -n "$path" ] || return 0
  [ "$first" -eq 0 ] || return 0 # main worktree
  [ "$bare" -eq 0 ] || return 0
  if [ "$detached" -eq 1 ] || [ -z "$branch" ]; then
    echo "keep $path: detached HEAD"
    KEPT=$((KEPT + 1))
    return 0
  fi
  if [ "$branch" = "$BASE_SHORT" ] || [ "$branch" = "$CURRENT_BRANCH" ]; then
    return 0
  fi
  if opted_out "$branch"; then
    echo "keep $path: branch.$branch.deleteMerged is false"
    KEPT=$((KEPT + 1))
    return 0
  fi
  if [ "$locked" -eq 1 ]; then
    echo "keep $path: locked"
    KEPT=$((KEPT + 1))
    return 0
  fi
  if fresh_branch "$branch"; then
    echo "keep $path: branch $branch has no commits since it was created"
    KEPT=$((KEPT + 1))
    return 0
  fi
  if ! is_merged "$branch"; then
    echo "keep $path: branch $branch is not merged into $BASE"
    KEPT=$((KEPT + 1))
    return 0
  fi
  local reason="$REASON"
  if [ -n "$(git -C "$path" status --porcelain)" ]; then
    echo "keep $path: branch $branch is merged but the worktree has changes"
    KEPT=$((KEPT + 1))
    return 0
  fi
  if [ "$YES" -eq 1 ]; then
    if git worktree remove "$path"; then
      echo "removed worktree $path: $(reason_text "$reason")"
      REMOVED=$((REMOVED + 1))
    else
      echo "keep $path: git worktree remove failed" >&2
      KEPT=$((KEPT + 1))
      return 0
    fi
  else
    echo "would remove worktree $path: $(reason_text "$reason")"
    WOULD=$((WOULD + 1))
  fi
  if [ "$KEEP_BRANCHES" -eq 0 ]; then
    delete_branch "$branch" "$reason"
  fi
}

# Parse "git worktree list --porcelain". Records are separated by blank lines.
# The extra echo gives the last record a closing blank line.
w_path="" w_branch="" w_detached=0 w_locked=0 w_bare=0 w_first=1
while IFS= read -r line; do
  case "$line" in
    "worktree "*) w_path="${line#worktree }" ;;
    "branch refs/heads/"*) w_branch="${line#branch refs/heads/}" ;;
    detached) w_detached=1 ;;
    locked*) w_locked=1 ;;
    bare) w_bare=1 ;;
    "")
      if [ -n "$w_path" ]; then
        if [ -n "$w_branch" ]; then
          SEEN_BRANCHES="$SEEN_BRANCHES$w_branch"$'\n'
        fi
        handle_worktree "$w_path" "$w_branch" "$w_detached" "$w_locked" "$w_bare" "$w_first"
        w_first=0
      fi
      w_path="" w_branch="" w_detached=0 w_locked=0 w_bare=0
      ;;
  esac
done < <(git worktree list --porcelain; echo)

if [ "$BRANCHES_MODE" -eq 1 ]; then
  while IFS= read -r ref; do
    branch="${ref#refs/heads/}"
    [ -n "$branch" ] || continue
    [ "$branch" != "$BASE_SHORT" ] || continue
    [ "$branch" != "$CURRENT_BRANCH" ] || continue
    opted_out "$branch" && continue
    if printf '%s' "$SEEN_BRANCHES" | grep -qxF -- "$branch"; then
      continue
    fi
    if is_merged "$branch"; then
      if [ "$YES" -eq 1 ]; then
        REMOVED=$((REMOVED + 1))
        echo "branch $branch: $(reason_text "$REASON")"
      else
        WOULD=$((WOULD + 1))
        echo "branch $branch: $(reason_text "$REASON")"
      fi
      delete_branch "$branch" "$REASON"
    fi
  done < <(git for-each-ref --format='%(refname)' refs/heads)
fi

if [ "$YES" -eq 1 ]; then
  echo "Done: $REMOVED removed, $KEPT kept."
else
  echo "Dry run: $WOULD would be removed, $KEPT kept. Pass --yes to remove."
fi
