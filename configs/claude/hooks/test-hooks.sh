#!/usr/bin/env bash
# Tests for the Claude Code hooks in this folder. Run: bash configs/claude/hooks/test-hooks.sh
# Each case feeds the hook the JSON that Claude Code sends and checks the
# decision (deny or allow) or the exit code.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
base_tmp=${TMPDIR:-/tmp}
fail=0
pass=0

pre() { # hook, command, expected (deny|allow)
  local out got
  local run=bash script mode
  read -r script mode <<<"$1"
  [[ $script == *.py ]] && run=python3
  out=$(jq -n --arg c "$2" --arg d "$PWD" '{tool_input: {command: $c}, cwd: $d}' | $run "$here/$script" $mode)
  local rc=$?
  if [[ $rc -ne 0 ]]; then got="exit $rc"
  elif jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null 2>&1; then got=deny
  else got=allow; fi
  if [[ $got == "$3" ]]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL %s: expected %s, got %s: %s\n' "$1" "$3" "$got" "$2"
  fi
}

pre_why() { # hook, command, text the reason must hold
  local out run=bash script mode
  read -r script mode <<<"$1"
  [[ $script == *.py ]] && run=python3
  out=$(jq -n --arg c "$2" --arg d "$PWD" '{tool_input: {command: $c}, cwd: $d}' | $run "$here/$script" $mode)
  if jq -e --arg w "$3" '.hookSpecificOutput.permissionDecisionReason | test($w)' <<<"$out" >/dev/null 2>&1; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s: the reason must hold %s: %s\n' "$1" "$3" "$out"
  fi
}

pre_mcp() { # hook, tool name, tool input JSON, expected (deny|allow)
  local out got
  local run=bash script mode
  read -r script mode <<<"$1"
  [[ $script == *.py ]] && run=python3
  out=$(jq -n --arg t "$2" --argjson i "$3" --arg d "$PWD" \
    '{tool_name: $t, tool_input: $i, cwd: $d}' | $run "$here/$script" $mode)
  local rc=$?
  if [[ $rc -ne 0 ]]; then got="exit $rc"
  elif jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null 2>&1; then got=deny
  else got=allow; fi
  if [[ $got == "$4" ]]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL %s: expected %s, got %s: %s %s\n' "$1" "$4" "$got" "$2" "$3"
  fi
}

# shell-guard.py host-switch
h='shell-guard.py host-switch'
pre "$h" 'nrs' deny
pre "$h" 'cd ~/dev/infra && nrs' deny
pre "$h" "sh -c 'nrs'" deny
pre "$h" 'bash -lc "darwin-rebuild switch --flake .#remus"' deny
pre "$h" 'sudo darwin-rebuild switch' deny
pre "$h" '/run/current-system/sw/bin/darwin-rebuild switch' deny
pre "$h" 'sudo env FOO=1 nixos-rebuild switch' deny
pre "$h" 'home-manager switch --flake .' deny
pre "$h" 'nh darwin switch .' deny
pre "$h" 'deploy .#alastor' deny
pre "$h" 'cd ~/dev/infra && deploy -s .#mrm-prod --skip-checks 2>&1 | tail -25' deny
pre "$h" 'nix run github:serokell/deploy-rs -- .#alastor' deny
pre "$h" './scripts/deploy alastor -l' deny
pre "$h" 'timeout 600 scripts/deploy alastor' deny
pre "$h" 'echo $(nrs)' deny
pre "$h" 'echo ok; nrs' deny
pre "$h" '/nix/store/abc-nixos-system/bin/switch-to-configuration switch' deny
pre "$h" 'git commit -m "fix: nrs failing on remus"' allow
pre "$h" "sh -c 'echo hi; nrs'" deny
pre "$h" '/usr/bin/env nrs' deny
pre "$h" 'sudo -u root nrs' deny
pre "$h" 'env -u FOO nrs' deny
pre "$h" 'timeout -s KILL 60 nrs' deny
pre "$h" 'exec -a x nrs' deny
pre "$h" 'crane-push nrs' deny
pre "$h" 'crane-push git push origin main' allow
pre "$h" '\nrs' deny
pre "$h" "\$'nrs'" deny
pre "$h" 'ssh alastor sudo nixos-rebuild switch' deny
pre "$h" 'ssh -p 22 root@alastor "nixos-rebuild switch"' deny
pre "$h" "ssh -oProxyCommand='nrs' alastor true" deny
pre "$h" "ssh -o 'LocalCommand nrs' alastor" deny
pre "$h" 'ssh -o Port=22 alastor uptime' allow
pre "$h" $'bash <<EOF\nnrs\nEOF' deny
pre "$h" $'cat <<EOF | sh\nsudo darwin-rebuild switch\nEOF' deny
pre "$h" $'cat <<<x\nnrs' deny
pre "$h" 'if true; then nrs; fi' deny
pre "$h" 'for h in a b; do deploy .#$h; done' deny
pre "$h" 'nix develop -c nrs' deny
pre "$h" 'echo "$(nrs)"' deny
pre "$h" 'echo `nrs`' deny
pre "$h" "rg 'deploy|nrs' nix/" allow
pre "$h" 'grep -rnE "(nixos-rebuild|darwin-rebuild)" docs/' allow
pre "$h" 'echo "{deploy}"' allow
pre "$h" 'git commit -m "fix(deploy): handle x"' allow
pre "$h" 'git commit -m "fix: a; nrs fails"' allow
pre "$h" 'git commit -m "fix: tune cache; deploy later"' allow
pre "$h" $'gh pr create --title "fix(deploy): x" --body "line one\ndeploy alastor later"' allow
pre "$h" 'echo "a | nrs docs"' allow
pre "$h" 'echo $((1<<4)); ls' allow
pre "$h" $'echo "template: <<EOF"\nnrs' deny
pre "$h" $'echo $((1 << n))\nnrs' deny
pre "$h" $'git commit -F - <<\\EOF\nfix: x\n\nnrs later\nEOF' allow
pre "$h" 'man darwin-rebuild | head' allow
pre "$h" 'echo $(date); nrs' deny
pre "$h" 'x=$(pwd); nrs' deny
pre "$h" '(cd x); nrs' deny
pre "$h" 'ls $(pwd)|nrs' deny
pre "$h" 'x=$(pwd)&& nrs' deny
pre "$h" 'diff <(a) <(b); nrs' deny
pre "$h" 'echo $(( (1+2) )); nrs' deny
pre "$h" $'echo $\'a\\\'b\'; nrs' deny
pre "$h" $'ls # x\nnrs' deny
pre "$h" $'echo a #b\nnrs' deny
pre "$h" 'echo a#b; nrs' deny
pre "$h" 'nix run nixpkgs#hello; nrs' deny
pre "$h" 'nix shell nixpkgs#hello -c nrs' deny
pre "$h" "sh <<< 'nrs'" deny
pre "$h" 'printf nrs | sh' deny
pre "$h" 'echo nrs | bash' deny
pre "$h" 'find . -exec nrs \;' deny
pre "$h" "su -c 'nrs'" deny
pre "$h" "su root -c 'nrs'" deny
pre "$h" 'setsid nrs' deny
pre "$h" 'flock /tmp/l nrs' deny
pre "$h" "env -S 'darwin-rebuild switch'" deny
pre "$h" "nix-shell --run 'nrs'" deny
pre "$h" "bash -c -- 'nrs'" deny
pre "$h" "eval 'darwin-rebuild switch --flake .'" deny
pre "$h" 'sudo --user root darwin-rebuild switch' deny
pre "$h" 'nix --extra-experimental-features flakes develop -c nrs' deny
pre "$h" 'op run -- deploy .#alastor' deny
pre "$h" 'sudo nix run github:serokell/deploy-rs .#alastor' deny
pre "$h" $'git commit -m "$(cat <<\'EOF\'\nfix(deploy): tidy\n\ndeploy the thing later\nEOF\n)"' allow
pre "$h" $'gh pr create --title t --body "$(cat <<\'EOF\'\n- (nrs) fix\nEOF\n)"' allow
pre "$h" $'git commit -F - <<\'COMMIT-MSG\'\nfix: a\n\ndeploy the thing\nCOMMIT-MSG' allow
pre "$h" 'command -v nrs' allow
pre "$h" 'command -v darwin-rebuild || echo missing' allow
pre "$h" 'echo "#1 nrs"' allow
pre "$h" 'nix build nixpkgs#hello' allow
pre "$h" 'git commit -m "docs: deploy notes"' allow
pre "$h" 'grep -rn deploy nix/' allow
pre "$h" 'nix flake check' allow
pre "$h" 'nix build .#darwinConfigurations.remus.system' allow
pre "$h" 'home-manager news' allow
pre "$h" 'nh search ripgrep' allow
pre "$h" 'cat scripts/deploy' allow
pre "$h" 'man darwin-rebuild' allow
pre "$h" $'git commit -F - <<EOF\nfix: thing\n\ndeploy alastor after this lands\nnrs too\nEOF' allow
pre "$h" $'cat <<\'EOF\' > notes.md\nnrs\nEOF\nnrs' deny

# shell-guard.py attribution
h='shell-guard.py attribution'
pre "$h" $'git commit -m "feat: x" -m "Co-Authored-By: Claude <noreply@anthropic.com>"' deny
pre "$h" $'git commit -F - <<EOF\nfix: y\n\nCo-authored-by: claude[bot] <x@users.noreply.github.com>\nEOF' deny
pre "$h" 'gh pr create --title "fix: z" --body "Generated with [Claude Code](https://claude.ai/code)"' deny
pre "$h" 'gh pr comment 3 --body "see https://claude.ai/code/session_123"' deny
pre "$h" $'git commit -m "fix: a" -m "Claude-Session: abc"' deny
pre "$h" 'gh issue create --title t --body "🤖 made by a bot"' deny
pre "$h" $'git commit -m "fix: a" -m "Co-Authored-By: Ada Lovelace <ada@example.com>"' allow
pre "$h" $'git commit -m "pkgs: add x" -m "Assisted-by: Claude Opus 5.5"' allow
pre "$h" $'git commit -m "fix: a" -m "Entire-Checkpoint: 9f8e7d"' allow
pre "$h" 'git commit -m "docs: explain the claude settings"' allow
pre "$h" 'echo "Co-Authored-By: Claude" > /dev/null' allow
pre "$h" 'git log --grep Co-Authored-By' allow
pre "$h" $'git commit -m x -m "Co-Authored-By: Sonnet 4.5 <noreply@anthropic.com>"' deny
pre "$h" $'git commit -m x -m "Co-authored-by: github-actions[bot] <x>"' deny
pre "$h" $'git -c commit.gpgsign=false commit -m x -m "Co-Authored-By: Claude <noreply@anthropic.com>"' deny
pre "$h" $'git --no-pager commit -m x -m "Co-Authored-By: Claude <c@x>"' deny
pre "$h" 'git commit -F /nonexistent/msg.txt' deny
mkdir -p "$base_tmp/sg-c/sub" && printf 'fix: x\n' >"$base_tmp/sg-c/sub/msg.txt"
pushd "$base_tmp/sg-c" >/dev/null && pre "$h" 'git -C sub commit -F msg.txt' allow; popd >/dev/null
pre "$h" 'git commit -m "fix: a" -m "Co-Authored-By: Ada <ada@example.com>"' allow
pre "$h" 'git tag -f v1.2.3 HEAD' allow
pre "$h" 'gh pr create -f --base main' allow
pre "$h" 'git notes add -f -m note HEAD' allow
pre "$h" "gh api -X GET search/commits -f q='claude.ai/code'" allow
pre "$h" "gh pr list --search 'Co-authored-by: Claude'" allow
pre "$h" $'git commit -m "feat: x\n\nSession: tokens expire after an hour"' allow
pre "$h" 'git commit -m x -m "Co-authored-by: Cursor Smith <cs@example.com>"' allow
pre "$h" 'git merge -m "Co-Authored-By: Claude <noreply@anthropic.com>" topic' deny
pre "$h" $'git commit -F - <<EOF\nfix: a\n\nSession: https://example.com/s/1\nEOF' deny
pre "$h" 'gh --repo o/r pr create --title t --body "Generated with Claude Code"' deny
pre "$h" 'git commit -m x -m "Co-Authored-By: dependabot <49699333+dependabot@users.noreply.github.com>"' deny
spaced="$(mktemp -d)/my msg.txt"
printf 'Co-Authored-By: Claude <noreply@anthropic.com>\n' >"$spaced"
pre "$h" "git commit -F \"$spaced\"" deny
rm -rf "$(dirname "$spaced")"
tmpmsg=$(mktemp)
printf 'fix: b\n\nCo-Authored-By: Claude <noreply@anthropic.com>\n' >"$tmpmsg"
pre "$h" "git commit -F $tmpmsg" deny
printf 'fix: b\n\nplain body\n' >"$tmpmsg"
pre "$h" "gh pr create --body-file $tmpmsg --title x" allow
printf 'Co-Authored-By: Claude <noreply@anthropic.com>\n' >"$tmpmsg"
pre "$h" "git commit -F$tmpmsg" deny
pre "$h" "gh api repos/o/r/issues/1/comments -F body=@$tmpmsg" deny
pre "$h" "cd $(dirname "$tmpmsg") && git commit -F $(basename "$tmpmsg")" deny
pre "$h" "cat $tmpmsg | git commit -F -" deny
pre "$h" "git commit -F - < $tmpmsg" deny
pre "$h" "gh pr create --title t --body \"\$(cat $tmpmsg)\"" deny
pre "$h" "git commit -m \"\$(<$tmpmsg)\"" deny
rm -f "$tmpmsg"

# shell-guard.py attribution: T3 Code's tools, which post GitHub text with no shell.
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"fix: x","body":"Generated with [Claude Code](https://claude.ai/code)"}' deny
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"fix: x","body":"why: it was broken"}' allow
pre_mcp "$h" mcp__t3-code__pull_request_respond \
  '{"body":"Co-Authored-By: Claude <noreply@anthropic.com>"}' deny
pre_mcp "$h" mcp__t3-code__comment_on_issue '{"body":"🤖 made by a bot"}' deny
pre_mcp "$h" mcp__t3-code__create_issue '{"title":"t","body":"Claude-Session: abc"}' deny
pre_mcp "$h" mcp__t3-code__pull_request_review \
  '{"comments":[{"body":"see https://claude.ai/code"}]}' deny
# A label or a reviewer login is a name GitHub owns, not text the agent wrote.
pre_mcp "$h" mcp__t3-code__pull_request_update '{"number":5,"addLabels":["🤖 automated"]}' allow
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"fix: x","body":"why","labels":["🤖 dependencies"]}' allow
# A label is still text on the pull request, so the other rules apply to it.
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"fix: x","body":"why","labels":["Co-Authored-By: Claude <x@anthropic.com>"]}' deny
pre_mcp "$h" mcp__t3-code__pull_request_update \
  '{"number":5,"addLabels":["Generated with Claude"]}' deny
# One string at a time: a pattern must not match across two harmless fields.
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"the footer is generated","body":"with Claude in mind"}' allow
pre_mcp "$h" mcp__t3-code__create_issue \
  '{"title":"docs: explain the claude settings","body":"Entire-Checkpoint: 9f8e7d"}' allow
# A tool that posts no text is not this hook's business.
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":"abc"}' allow

# require-adversarial-review.sh: run in a repo with no review marker.
rrepo=$(mktemp -d)
git -C "$rrepo" init -q -b work
git -C "$rrepo" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m init
pushd "$rrepo" >/dev/null
h=require-adversarial-review.sh
pre "$h" 'gh pr create --title "fix: x" --body y' deny
pre "$h" 'git push origin HEAD && gh pr create --fill' deny
pre "$h" $'python3 - <<\'EOF\'\nnote = "A hook blocks gh pr create until review"\nEOF' allow
pre "$h" 'gh pr view 3' allow
pre "$h" $'bash <<EOF\ngh pr create --fill\nEOF' deny
pre "$h" $'cat <<<x\ngh pr create --fill' deny
pre "$h" 'git commit -m "docs: gh pr create needs a review"' allow
pre "$h" 'x=$(git rev-parse HEAD); gh pr create --fill' deny
pre "$h" "sh -c 'gh pr create --fill'" deny
# T3 Code opens the PR with its own tool, with no shell.
pre_mcp "$h" mcp__t3-code__pull_request_create '{"title":"fix: x","body":"y","head":"work"}' deny
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"fix: x","body":"y","head":"other-branch"}' deny
pre_mcp "$h" mcp__t3-code__pull_request_respond '{"body":"a reply"}' allow
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":"abc"}' allow
# The tool pushes the thread's branch, so a state the hook cannot resolve is a
# deny. The same states on the Bash path stay allowed.
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"t","body":"b","head":"x","environmentId":"other-machine"}' deny
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"t","body":"b","head":"jaspermayone/42-a-fix"}' deny
# Without head the hook cannot know the branch that is pushed.
pre_mcp "$h" mcp__t3-code__pull_request_create '{"title":"t","body":"b"}' deny
mkdir -p "$rrepo/.git/adversarial-review" && echo done >"$rrepo/.git/adversarial-review/work"
pre "$h" 'gh pr create --fill' allow
pre_mcp "$h" mcp__t3-code__pull_request_create '{"title":"fix: x","body":"y","head":"work"}' allow
# The marker is per branch, so another worktree's branch still needs its own.
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"fix: x","body":"y","head":"other-branch"}' deny
echo done >"$rrepo/.git/adversarial-review/other-branch"
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"fix: x","body":"y","head":"other-branch"}' allow
echo done >"$rrepo/.git/adversarial-review/jaspermayone__42-a-fix"
pre_mcp "$h" mcp__t3-code__pull_request_create \
  '{"title":"fix: x","body":"y","head":"jaspermayone/42-a-fix"}' allow
popd >/dev/null
rm -rf "$rrepo"

# The MCP gate fails closed where it cannot find the repo or the branch.
nogit=$(mktemp -d)
pushd "$nogit" >/dev/null
pre_mcp "$h" mcp__t3-code__pull_request_create '{"title":"t","body":"b","head":"x"}' deny
pre "$h" 'gh pr create --repo o/r --fill' allow # the Bash path still allows
popd >/dev/null
rm -rf "$nogit"
drepo=$(mktemp -d)
git -C "$drepo" init -q -b work
git -C "$drepo" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m init
git -C "$drepo" checkout -q --detach
pushd "$drepo" >/dev/null
pre_mcp "$h" mcp__t3-code__pull_request_create '{"title":"t","body":"b","head":"work"}' deny
popd >/dev/null
rm -rf "$drepo"

# A payload with no cwd: `git -C ""` would answer for the hook's own directory.
nocwd=$(jq -n '{tool_name:"mcp__t3-code__pull_request_create",tool_input:{title:"t",body:"b",head:"work"}}' |
  bash "$here/require-adversarial-review.sh")
if jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$nocwd" >/dev/null 2>&1; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  printf 'FAIL require-adversarial-review.sh: a call with no cwd must deny, got: %s\n' "$nocwd"
fi

# shell-guard.py executor: no GitHub through the Executor connector.
h='shell-guard.py executor'
# The app's own tool, on both servers. Every operation is refused, read or not.
pre_mcp "$h" mcp__claude_ai_Executor__github '{"operation":"api.pulls.create","input":{}}' deny
pre_mcp "$h" mcp__claude_ai_Executor__github '{"operation":"api.repos.get","input":{}}' deny
pre_mcp "$h" mcp__executor__github '{"operation":"api.issues.listComments"}' deny
pre_mcp "$h" mcp__claude_ai_Executor__github '{}' deny
# call: the path says which app.
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":{"path":"tools.github.pulls.create","input":{}}}' deny
pre_mcp "$h" mcp__executor__call '{"calls":{"path":"tools.github.issues.list","input":{}}}' deny
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":{"path":"github.issues.list","input":{}}}' deny
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":{"path":"tools[\"github\"].issues.list","input":{}}}' deny
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":{"path":"tools.GitHub.issues.list","input":{}}}' deny
# One github call in a list of several is still a github call.
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":[{"path":"tools.phial.recall","input":{}},{"path":"tools.github.pulls.create","input":{}}]}' deny
# Another app passes, also with a github.com URL in its input.
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":{"path":"tools.phial.recall","input":{"q":"x"}}}' allow
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":{"path":"tools.linkace.links.create","input":{"url":"https://github.com/jaspermayone/infra/pull/1"}}}' allow
pre_mcp "$h" mcp__executor__call '{"calls":[{"path":"tools.tailscale.devices.list","input":{}}]}' allow
# A target the hook cannot read is a deny, not an allow.
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":{"input":{}}}' deny
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":[]}' deny
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":"tools.phial.recall"}' deny
pre_mcp "$h" mcp__claude_ai_Executor__call '{}' deny
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":{"path":"   ","input":{}}}' deny
# execute: the program names the namespace.
pre_mcp "$h" mcp__claude_ai_Executor__execute '{"code":"const pr = await tools.github.api.pulls.create({}); return pr"}' deny
pre_mcp "$h" mcp__executor__execute '{"code":"return tools[\"github\"].api.repos.get({})"}' deny
pre_mcp "$h" mcp__claude_ai_Executor__execute '{"code":"const { github, phial } = tools; return github.api.repos.get({})"}' deny
pre_mcp "$h" mcp__claude_ai_Executor__execute '{"code":"return tools . github . api.repos.get({})"}' deny
# The scan reads the program raw, so the name github in it is a refusal even
# when the program calls another app. An earlier version removed comments and
# quoted strings first to allow these three, and a reviewer broke it with one
# apostrophe in a template literal: the strip swallowed the rest of the program
# and hid a real `tools.github` call. The remedy for an honest program is
# `call`, which reads only the path, so these stay refused on purpose.
pre_mcp "$h" mcp__claude_ai_Executor__execute '{"code":"return tools.phial.recall({q:\"github\"})"}' deny
pre_mcp "$h" mcp__claude_ai_Executor__execute '{"code":"// read the github.com page\nreturn tools.exa.search({query:\"github actions\"})"}' deny
pre_mcp "$h" mcp__claude_ai_Executor__execute '{"code":"return tools.linkace.links.create({url:\"https://github.com/x/y\"})"}' deny
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":{"path":"tools.linkace.links.create","input":{"url":"https://github.com/x/y"}}}' allow
# The three programs a round 2 reviewer used to hide a real github call.
pre_mcp "$h" mcp__claude_ai_Executor__execute '{"code":"const m = `Jaspers repo`; return await tools.github.repos.get({})"}' deny
pre_mcp "$h" mcp__claude_ai_Executor__execute '{"code":"const u = `https://api.example.com`; return await tools.github.repos.get({})"}' deny
pre_mcp "$h" mcp__claude_ai_Executor__execute '{"code":"const re = /dont/; return await tools.github.issues.list({})"}' deny
pre_mcp "$h" mcp__claude_ai_Executor__execute '{}' deny
# The gated set is exactly three tools: the rest of Executor keeps working.
pre_mcp "$h" mcp__claude_ai_Executor__search '{"query":"github pulls create"}' allow
pre_mcp "$h" mcp__claude_ai_Executor__describe '{"paths":["tools.github.api.pulls.create"]}' allow
pre_mcp "$h" mcp__claude_ai_Executor__resume '{"requestId":"abc"}' allow
pre_mcp "$h" mcp__claude_ai_Executor__phial '{"operation":"recall"}' allow
pre_mcp "$h" mcp__executor__skills '{}' allow
# The executor mode is not the attribution mode: it must not scan text, and
# the attribution mode must not gate an Executor call.
pre_mcp "$h" mcp__claude_ai_Executor__call '{"calls":{"path":"tools.phial.remember","input":{"text":"Co-Authored-By: Claude <noreply@anthropic.com>"}}}' allow

# shell-guard.py pr-merge: a merge needs a review of the commit it merges.
h='shell-guard.py pr-merge'
mrepo=$(mktemp -d)
git -C "$mrepo" init -q -b work
git -C "$mrepo" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m init
git -C "$mrepo" remote add origin git@github.com:jaspermayone/infra.git
msha=$(git -C "$mrepo" rev-parse HEAD)
other=1111111111111111111111111111111111111111
mdir="$mrepo/.git/adversarial-review"
mkdir -p "$mdir"
pushd "$mrepo" >/dev/null

# With no marker, every path is refused.
pre_mcp "$h" mcp__t3-code__pull_request_merge "{\"expectedHeadSha\":\"$msha\"}" deny
pre "$h" "gh pr merge --match-head-commit $msha" deny

# A branch marker records that a review ran on a branch, not that it passed,
# and every marker written before this gate holds a commit in its content. The
# gate reads names only, so neither unlocks a merge.
printf '%s\n' "$msha" >"$mdir/work"
pre_mcp "$h" mcp__t3-code__pull_request_merge "{\"expectedHeadSha\":\"$msha\"}" deny
pre "$h" "gh pr merge --match-head-commit $msha" deny
printf 'deadbee notes\n' >"$mdir/work"
pre "$h" "gh pr merge --match-head-commit deadbee1234567890123456789012345678901234" deny
rm -f "$mdir/work"

# The sha- marker is what the skill writes when the council passed.
printf '%s reviewed by opus,sonnet, round 1\n' "$msha" >"$mdir/sha-$msha"
pre_mcp "$h" mcp__t3-code__pull_request_merge "{\"expectedHeadSha\":\"$msha\"}" allow
pre "$h" "gh pr merge --match-head-commit $msha" allow
# A repository named in the call only narrows the crane exemption. Replacing
# the verified origin with it let one field merge an unreviewed commit.
pre_mcp "$h" mcp__t3-code__pull_request_merge "{\"expectedHeadSha\":\"$other\",\"repository\":\"cranebrowser/crane\"}" deny
pre "$h" "gh pr merge 12 --squash --delete-branch --match-head-commit=$msha" allow
# The allowlist matches the command text whole, so a wrapper is refused: a
# wrapper is also how a merge would be hidden from it.
pre "$h" "sh -c 'gh pr merge --match-head-commit $msha'" deny
pre "$h" "gh pr merge 12 --squash --delete-branch --match-head-commit $msha" allow
pre "$h" "cd \"$mrepo\" && gh pr merge 3 --squash --match-head-commit $msha" allow
pre "$h" "gh pr merge --help" allow
# A merge with no pinned commit is refused by the rule, not by the crash
# handler: with the flag and its sha made optional in MERGE_PINNED, the form matches, the
# sha group is empty and head_refusal raises, which denies for the wrong
# reason. Checking the text is what tells those two apart.
pre_why "$h" "gh pr merge 5 --squash" "no --match-head-commit"
pre_why "$h" "gh pr merge 5 --squash --admin --match-head-commit $msha" "not in the one form this gate allows"
pre_why "$h" "gh pr merge 5 --squash --match-head-commit $other" "no finished adversarial review"
pre "$h" "gh pr merge 5 --disable-auto" allow
pre "$h" "gh pr view 5 --json mergeable,mergeStateStatus" allow
pre "$h" "gh search issues --repo jaspermayone/infra pr merge" allow
pre "$h" "git commit -m \"fix: gh pr merge needs a review\"" allow

# Every form the council broke the old parser with. Each one merged an
# unreviewed commit, or merged past the gate, while the suite passed.
# Round 1: a flag between the words, a second merge in the line, --auto, a
# repeated flag, and the api and stack paths.
pre "$h" "gh pr -R o/r merge 5 --squash --match-head-commit $msha" deny
pre "$h" "gh pr merge 1 --squash --match-head-commit $msha && gh pr merge 2 --squash" deny
pre "$h" "gh pr merge 5 --squash --match-head-commit $msha --auto" deny
pre "$h" "gh pr merge 5 --squash --match-head-commit=true" deny
pre "$h" "gh pr merge 5 --squash --match-head-commit $msha --match-head-commit $other" deny
pre "$h" "gh pr merge 5 --squash --admin --match-head-commit $msha" deny
pre "$h" "gh api -X PUT repos/o/r/pulls/5/merge" deny
pre "$h" "gh stack merge" deny
# Round 2: a line continuation, a repo override, a URL, a variable, and a
# flag value that swallowed the next word.
pre "$h" "$(printf 'gh pr merge 5 --squash --match-head-commit %s \\\n  --admin' "$msha")" deny
pre "$h" "$(printf 'gh pr merge 5 --squash --match-head-commit %s \\\n  --match-head-commit %s' "$msha" "$other")" deny
pre "$h" "$(printf 'gh \\\n  pr merge 5 --squash')" deny
pre "$h" "$(printf 'gh pr mer\\\nge 5 --squash')" deny
pre "$h" "$(printf 'gh pr merge 5 --squash\n--match-head-commit %s' "$msha")" deny
pre "$h" "gh pr merge 5 -R jaspermayone/infra --squash --match-head-commit $msha" deny
pre "$h" "GH_REPO=jaspermayone/infra gh pr merge 42 --squash --match-head-commit $msha" deny
pre "$h" "gh pr merge https://github.com/o/r/pull/42 --squash --match-head-commit $msha" deny
pre "$h" "gh pr merge 5 --squash --match-head-commit \"\$(git rev-parse HEAD)\"" deny
pre "$h" "gh pr merge 5 --squash --body -h" deny
pre "$h" "gh pr merge 5 --squash --body --disable-auto" deny
pre "$h" "gh pr merge 5 --squash --subject -h" deny
pre "$h" "echo x; cd $mrepo && gh pr merge 5 --squash" deny
pre "$h" "curl -X PUT https://api.github.com/repos/o/r/pulls/5/merge" deny

# Round 3. NO_META is the single guarantee the two widest allow branches rest
# on, and it had no test at all: taking any one character out of it left the
# suite green. One case per character, each inside a head the gate calls safe.
pre "$h" "echo x; gh pr merge 5 --squash" deny
pre "$h" "echo x | gh pr merge 5 --squash" deny
pre "$h" "echo x & gh pr merge 5 --squash" deny
pre "$h" "echo \$(gh pr merge 5 --squash)" deny
pre "$h" "echo \`gh pr merge 5 --squash\`" deny
pre "$h" "cat <(gh pr merge 5 --squash)" deny
pre "$h" "cat >(gh pr merge 5 --squash)" deny
pre "$h" "git tag -m \"gh pr merge 5 now!\" v1" deny
pre "$h" "$(printf 'echo x\ngh pr merge 5 --squash')" deny
# zsh runs these with no character the allowlist used to refuse: `=( )` is
# process substitution and `*(e:...:)` is a glob qualifier that executes.
pre "$h" "cat =(gh pr merge 5 --squash)" deny
pre "$h" "gh pr view 5 --json mergeable =(gh pr merge 5 --squash)" deny
pre "$h" "echo *(e:\"gh pr merge 5\":)" deny
pre "$h" "echo ?(gh pr merge 5 --squash)" deny
# A comment ends at the newline even after a `\`, so joining the lines made a
# second command invisible. The forms are matched on the raw text for this.
pre "$h" "$(printf 'echo ok # x \\\ngh pr merge 5 --squash --admin')" deny
pre "$h" "$(printf 'gh pr view 5 # x \\\ngh pr merge 5 --squash')" deny
# Four git verbs take a command as a flag value and run it.
pre "$h" "git rebase -x \"gh pr merge 5 --squash\" HEAD~1" deny
pre "$h" "git rebase --exec \"gh pr merge 5 --squash\" HEAD~1" deny
# The space form, which git accepts and runs. The `=` form is refused by the
# `=` in NO_META whatever the verb list says, so it told these apart from
# nothing.
pre "$h" "git push --receive-pack \"gh pr merge 5 --squash\" origin HEAD" deny
pre "$h" "git pull --upload-pack \"gh pr merge 5 --squash\" origin" deny
# A head is a shell word, not a program: `cat` is an alias for `bat`, whose
# --pager runs its argument. `rg --pre` and `sort --compress-program` do too.
pre "$h" "cat --paging always --pager \"gh pr merge 5 --squash\" /etc/hosts" deny
pre "$h" "rg --pre gh-stack x merge" deny
pre "$h" "sort --compress-program gh-stack merge" deny
# Joining the lines can destroy a `gh` as easily as it builds a `merge`: with
# the backslash right after a letter the joined text reads `# agh pr merge`,
# and the trigger saw no gh at all. The trigger now reads the text both ways.
pre "$h" "$(printf 'echo ok # a\\\ngh pr merge 5 --squash --admin')" deny
pre "$h" "$(printf '#a\\\ngh pr merge 5 --squash')" deny
pre "$h" "$(printf 'true #a\\\ngh pr merge 7 --merge --admin')" deny
# A merge through the API names no gh subcommand.
pre "$h" "curl -X POST https://api.github.com/repos/o/r/merges" deny
pre "$h" "curl -d mergePullRequest https://api.github.com/graphql" deny
pre "$h" "curl -d enablePullRequestAutoMerge https://api.github.com/graphql" deny
# An extension binary merges; a branch or a folder that merely holds `gh-`
# does not, which is why the names are listed rather than taken as any word.
pre "$h" "git push -u origin jaspermayone/113-gh-merge-gate" allow
pre "$h" "ls /tmp/gh-merge-notes" allow
pre "$h" "git fetch origin gh-pages" allow
pre "$h" "git fetch --upload-pack \"gh pr merge 5 --squash\" origin" deny
# `git config` builds an alias that merges later under a name no trigger sees.
pre "$h" "git config alias.x \"gh pr merge 5 --squash\"" deny
# The volume is case-insensitive, so GH is gh; gh-stack is the extension's own
# binary and merges a stack.
pre "$h" "GH pr merge 5 --squash" deny
pre "$h" "gh-stack merge main --yes" deny
# The cd path must be literal and absolute: the gate reads that folder's
# markers, so a relative or metacharacter path points it somewhere else.
pre "$h" "cd ../other && gh pr merge 5 --squash --match-head-commit $msha" deny
pre "$h" "cd /a;x && gh pr merge 5 --squash --match-head-commit $msha" deny
# A no-op form takes nothing after it.
pre "$h" "gh pr merge --help; gh pr merge 5 --squash" deny
pre "$h" "gh pr merge 5 --disable-auto && gh pr merge 5 --squash" deny

# Allowed again, or still: a folder of one's own named merges, a trailing
# newline on a good merge, and a `~/` checkout path, which CLAUDE.md and the
# README both use. The `~/` case asserts the reason, so it passes wherever the
# suite runs: either answer proves the form matched and the path was resolved.
# 50,000 spaces took 11.7 s before the tails stopped matching a space two
# ways, which is past the hook's 10 s timeout in settings.json.
slow=$(python3 -c "print('echo ' + ' '*50000 + ';gh pr merge 5 --squash')")
if out=$(jq -n --arg c "$slow" --arg d "$PWD" '{tool_input:{command:$c},cwd:$d}' |
    timeout 5 python3 "$here/shell-guard.py" pr-merge) &&
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null 2>&1; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  printf 'FAIL shell-guard.py pr-merge: 50,000 spaces must deny inside 5s, got: %s\n' "${out:-timeout}"
fi

# A chain or a pipe of commands that only read is allowed (safe_chain).
pre "$h" "gh pr checks 5; gh pr view 5 --json mergeable,mergeStateStatus" allow
pre "$h" "sleep 20; gh pr checks 5 -R o/r --watch --interval 20; gh pr view 5 -R o/r --json mergeable" allow
pre "$h" "gh pr view 5 --json mergeStateStatus -q .mergeStateStatus 2>&1 | tail -5" allow
pre "$h" "$(printf 'git log --oneline -3\ngh pr view 5 --json mergeable')" allow
pre "$h" "cd $mrepo && gh pr view 5 --json mergeable || true" allow
pre "$h" "gh api repos/o/r --jq '{allow_squash_merge,allow_merge_commit}'" allow
pre "$h" "gh api --paginate 'repos/o/r/pulls?state=all&per_page=9' --jq '.[] | select(.merged_at != null) | .number' | head -5" allow
pre "$h" "gh api repos/o/r/pulls/5/merge" allow
pre "$h" "grep -n 'gh pr merge(' notes.md | head -3" allow
pre "$h" "git commit -m 'fix(hooks): gh pr merge needs a review'" allow
pre "$h" "gh pr view 5 --json state,mergeable --jq 'select(.state==\"OPEN\") | .mergeable'" allow
pre "$h" "gh api repos/o/r/pulls --jq '.[] | select(.merge_commit_sha != \"\") | .number' 2> /dev/null" allow
pre "$h" "gh pr view 5 --json mergeable; echo '---'; gh pr checks 5" allow
pre "$h" "gh api -X GET repos/o/r/pulls/5/merge" allow
pre "$h" "git log --oneline | grep merge | uniq -c; gh pr checks 5" allow
# Every command in the chain is read, and one that is not safe refuses all.
pre "$h" "gh pr view 5 --json mergeable; gh pr merge 5 --squash" deny
pre "$h" "gh pr view 5 --json mergeable;gh pr merge 5 --squash" deny
pre "$h" "gh pr view 5 --json mergeable | sh" deny
pre "$h" "echo 'gh pr merge 5 --squash' | sh" deny
pre "$h" "echo 'gh pr merge 5' | xargs -I_ sh -c _" deny
pre "$h" "gh pr checks 5 && gh stack merge" deny
pre "$h" "gh pr checks 5 & gh pr merge 5" deny
pre "$h" "gh pr checks 5 |& gh-stack merge" deny
pre "$h" "$(printf 'gh pr view 5 --json mergeable\ngh pr merge 5 --squash')" deny
pre "$h" "gh pr view 5 --json mergeable > /tmp/x" deny
pre "$h" "gh pr view 5 --json mergeable 2>/tmp/x" deny
# A quote in a comment or in double quotes opens nothing, so the merge that
# follows it is a command.
pre "$h" "$(printf "echo ok # it's\ngh pr merge 5 --squash #'")" deny
pre "$h" "$(printf "echo ok # it's a\\\\\ngh pr merge 5 --squash #'")" deny
pre "$h" "echo \"it's\"; gh pr merge 5 --squash; echo \"it's\"" deny
pre "$h" "gh pr 'merge' 5 --squash" deny
pre "$h" "'gh' pr merge 5 --squash" deny
pre "$h" "echo 'a' \$(gh pr merge 5) 'b'" deny
pre "$h" "echo 'a'; gh pr merge 5; echo 'b'" deny
pre "$h" "echo 'a\"b'; gh pr merge 5; echo 'a\"b'" deny
pre "$h" "echo \\'; gh pr merge 5; echo \\'" deny
# printf runs code in a quoted argument, and uniq writes its second one.
pre "$h" "printf %d 'path[\$(gh pr merge 5 --squash)]'" deny
pre "$h" "printf -v 'a[\$(gh pr merge 5 --squash)]' x" deny
pre "$h" "gh pr view 5 --json mergeable; printf '%d' 'argv[\`gh pr merge 5\`]'" deny
pre "$h" "echo 'gh pr merge 5' | uniq - .git/hooks/pre-commit" deny
# gh api passes only when it cannot write.
pre "$h" "gh api repos/o/r/pulls/5/merge -X PUT" deny
pre "$h" "gh api repos/o/r/pulls/5/merge -XPUT" deny
pre "$h" "gh api repos/o/r/pulls/5/merge '-XPUT'" deny
pre "$h" "gh api '-XPUT' repos/o/r/pulls/5/merge" deny
# A quoted flag is one word, also with a separator in it.
pre "$h" "gh api repos/o/r/pulls/5/merge '-q . | true' -XPUT" deny
pre "$h" "gh api repos/o/r/pulls/5/merge '-q .; echo' --method PUT" deny
pre "$h" "gh api repos/o/r/pulls/5/merge '--jq=.merged | true' -X PUT" deny
pre "$h" "gh api repos/o/r/pulls/5/merge '--jq=. -q' ''-XPUT" deny
pre "$h" "gh api repos/o/r/merges '-q .; echo' -f 'base=main' -f 'head=x'" deny
pre "$h" "gh api ''-q --jq repos/o/r/pulls/5/merge" deny
pre "$h" "git log -1 --format'=gh pr merge 5' --output'=.git/hooks/pre-commit'" deny
pre "$h" "git log -1 --format 'gh pr merge 5;' --output .git/hooks/pre-commit" deny
pre "$h" "git log -1 --format 'gh pr merge 5;' '--output=x'" deny
pre "$h" "gh api repos/o/r/pulls/5/merge --jq='.merged'" allow
pre "$h" "gh api repos/o/r/pulls/5/merge --method PUT" deny
pre "$h" "gh api -X GET repos/o/r/pulls/5/merge -X PUT" deny
pre "$h" "gh api -X GETX repos/o/r/pulls/5/merge" deny
pre "$h" "gh api repos/o/r/pulls/5/merge --method=PUT" deny
pre "$h" "gh api repos/o/r/merges -f 'base=main' -f 'head=x'" deny
pre "$h" "gh api repos/o/r/merges --input body.json" deny
pre "$h" "gh api repos/o/r/pulls/5/merge -H 'X-HTTP-Method-Override: PUT'" deny
pre "$h" "gh api repos/o/r/pulls/5/merge --jq -XPUT" deny
pre "$h" "gh api repos/o/r/pulls/5/merge -iXPUT" deny
pre "$h" "gh api graphql -f 'query=mutation{mergePullRequest(input:{}){clientMutationId}}'" deny

pre "$h" "ls /tmp/merges" allow
pre "$h" "mkdir -p /tmp/merges && echo hi" allow
pre "$h" "gh pr merge 5 --squash --match-head-commit $msha"$'\n' allow
pre "$h" "gh pr merge 5 --squash --match-head-commit $msha"$'\r' allow
home_bak=$HOME
export HOME=$(dirname "$mrepo")
pre_why "$h" "cd ~/$(basename "$mrepo") && gh pr merge --match-head-commit $other" "no finished adversarial review"
export HOME=$home_bak

# The attacks above cannot isolate every character in NO_META: with `(` and `)`
# refused, a `$` on its own expands a variable and runs nothing, so no command
# proves the `$` is needed. Assert the class itself, so dropping any one
# character fails here even when no attack reaches it.
meta_out=$(python3 - "$here/shell-guard.py" <<'PY'
import importlib.util, re, sys
spec = importlib.util.spec_from_file_location("sg", sys.argv[1])
sg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sg)
want = ";&|<>$`\\!(){}*=?\n"
missing = [c for c in want if re.fullmatch(sg.NO_META, c)]
keep = "-_.,:/'\"+@#%^~[] \tabcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
extra = [c for c in keep if not re.fullmatch(sg.NO_META, c)]
print("missing=" + repr("".join(missing)) + " extra=" + repr("".join(extra)))
PY
)
if [[ $meta_out == "missing='' extra=''" ]]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  printf 'FAIL NO_META must refuse every shell metacharacter and allow plain text: %s\n' "$meta_out"
fi
# A skipped review keeps its reason as the content; the name still carries the
# commit, so a docs-only change is not stuck.
printf 'skipped: docs-only\n' >"$mdir/sha-$msha"
pre_mcp "$h" mcp__t3-code__pull_request_merge "{\"expectedHeadSha\":\"$msha\"}" allow
printf '%s\n' "$msha" >"$mdir/sha-$msha"

# The five forms that got past the first version of this gate.
pre "$h" "gh pr merge 1 --match-head-commit $msha && gh pr merge 2 --squash" deny
pre "$h" 'gh pr -R o/r merge 5 --squash' deny
pre "$h" 'gh pr --repo o/r merge 5 --auto' deny
pre "$h" "gh pr merge 1 --match-head-commit $msha --auto=true" deny
pre "$h" "gh pr merge 1 --match-head-commit $msha --match-head-commit $other" deny

# Merge commands the gate cannot pin to a commit are refused outright.
pre "$h" 'gh api -X PUT repos/o/r/pulls/5/merge' deny
pre "$h" 'gh api --method PUT repos/o/r/pulls/12/merge -f merge_method=squash' deny
pre "$h" "gh api graphql -f query='mutation{mergePullRequest(input:{pullRequestId:\"x\"}){id}}'" deny
pre "$h" "gh api graphql -f query='mutation{enablePullRequestAutoMerge(input:{}){id}}'" deny
pre "$h" 'gh stack merge main --yes' deny
pre "$h" 'gh repo merge-queue something' deny

# The flags CLAUDE.md and settings.json rule out, even on a reviewed commit.
pre_mcp "$h" mcp__t3-code__pull_request_merge "{\"expectedHeadSha\":\"$msha\",\"auto\":true}" deny
pre_mcp "$h" mcp__t3-code__pull_request_merge "{\"expectedHeadSha\":\"$msha\",\"stack\":true}" deny
pre_mcp "$h" mcp__t3-code__pull_request_merge "{\"expectedHeadSha\":\"$msha\",\"environmentId\":\"abc\"}" deny
pre "$h" "gh pr merge --auto --match-head-commit $msha" deny
pre "$h" "gh pr merge --squash --admin --match-head-commit $msha" deny
pre "$h" "gh pr merge --admin=true --match-head-commit $msha" deny
# A flag this gate was never checked against is refused, not guessed at.
pre "$h" "gh pr merge --make-it-so --match-head-commit $msha" deny

# A merge the gate cannot pin to a commit at all.
pre_mcp "$h" mcp__t3-code__pull_request_merge '{}' deny
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":""}' deny
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":"not-a-hash"}' deny
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":12345}' deny
pre "$h" 'gh pr merge' deny
pre "$h" 'gh pr merge 12 --squash --delete-branch' deny
pre "$h" 'gh pr merge --match-head-commit' deny
# A hook reads the command before any shell runs it, so only a literal hash
# can be checked, and an abbreviated hash is not one.
pre "$h" 'gh pr merge 1 --match-head-commit $(git rev-parse HEAD)' deny
pre "$h" 'gh pr merge 1 --match-head-commit "$sha"' deny
pre "$h" "gh pr merge 1 --match-head-commit ${msha:0:10}" deny

# Commands that merge nothing must pass.
pre "$h" 'gh pr merge 5 --disable-auto' allow
pre "$h" 'gh pr merge --help' allow
pre "$h" 'gh pr merge -h' allow
pre "$h" 'gh pr list --search merge' allow
pre "$h" 'gh pr view 5 --json headRefOid' allow
pre "$h" 'gh search issues --repo jaspermayone/infra pr merge' allow
pre "$h" 'git merge --ff-only topic' allow
pre "$h" 'echo "gh pr merge --auto"' allow
pre "$h" 'git commit -m "fix: gh pr merge needs a review"' allow
pre "$h" 'gh pr create --title t --body b' allow
pre_mcp "$h" mcp__t3-code__pull_request_create '{"title":"t","head":"work"}' allow
pre_mcp "$h" mcp__t3-code__pull_request_read '{"number":12}' allow

# A repo with its own merge flow asks for no review marker. settings.json: for
# cranebrowser/crane the engine gate plus gh-signoff replaces human review, and
# `gh pr merge --squash` is allowed there. --admin never is.
git -C "$mrepo" remote set-url origin git@github.com:cranebrowser/crane.git
pre "$h" 'gh pr merge 5 --squash' allow
pre "$h" 'gh pr merge 5 --squash --admin' deny
pre "$h" 'gh pr merge 5 --squash --auto' deny
pre "$h" 'gh stack merge main --yes' deny
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":"not-reviewed-here"}' allow
# The exemption is crane's recorded form and nothing else. Reached from the
# pinned form it let any merge flag through on an unreviewed commit, because
# the flow was read before the two forms were told apart.
pre "$h" "gh pr merge 5 --rebase --match-head-commit $other" deny
pre "$h" "gh pr merge 5 --merge --match-head-commit $other" deny
# The pin is allowed with crane's form, on any commit: crane records no marker,
# so reading the pinned form as "needs a marker" left the unpinned command as
# the only way through, which is the weaker one. CLAUDE.md asks for the pin.
pre "$h" "gh pr merge 5 --squash --match-head-commit $other" allow
pre "$h" "gh pr merge 5 --squash --delete-branch --match-head-commit $other" allow
pre "$h" "gh pr merge 5 --delete-branch --squash" allow
pre "$h" "gh pr merge 5 --squash --match-head-commit $msha" allow
# The method is read here as the merge flag is read on the Bash side.
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":"not-reviewed-here","method":"rebase"}' deny
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":"not-reviewed-here","method":"squash"}' allow
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":"not-reviewed-here","repository":"https://github.com/cranebrowser/crane/pull/5"}' allow
# A repository named in the call narrows it here too.
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":"not-reviewed-here","repository":"cranebrowser/crane.git"}' allow
pre_mcp "$h" mcp__t3-code__pull_request_merge '{"expectedHeadSha":"not-reviewed-here","repository":"jaspermayone/infra"}' deny
git -C "$mrepo" remote set-url origin git@github.com:jaspermayone/infra.git
pre "$h" 'gh pr merge 5 --squash' deny
popd >/dev/null

# Outside a checkout the gate cannot read a marker, so it refuses.
pushd "$base_tmp" >/dev/null
pre_mcp "$h" mcp__t3-code__pull_request_merge "{\"expectedHeadSha\":\"$msha\"}" deny
pre "$h" "gh pr merge --match-head-commit $msha" deny
# `cd <repo> &&` points the gate at the repo that holds the marker, and the
# path is taken from the parsed words, so quotes and spaces survive.
pre "$h" "cd $mrepo && gh pr merge --match-head-commit $msha" allow
pre "$h" "cd \"$mrepo\" && gh pr merge --match-head-commit $msha" allow
pre "$h" "cd $mrepo && gh pr merge --match-head-commit $other" deny

# A payload with no cwd must deny, and must not fall back to the folder the
# hook itself runs in. The test runs from a checkout that holds a marker for
# the very commit it asks to merge, so the fallback would answer allow: with
# `cwd or os.getcwd()` restored in pr_merge_refusal, this case fails.
printf '%s\n' "$other" >"$mdir/sha-$other"
# From inside that checkout: the fallback would read this folder, find the
# marker and allow. Run from $base_tmp, which is no checkout, the fallback
# refuses for its own reason and the case cannot tell the two apart.
pushd "$mrepo" >/dev/null
for mode in pr-merge executor attribution host-switch; do
  out=$(jq -n --arg s "$other" '{tool_name:"mcp__t3-code__pull_request_merge",tool_input:{expectedHeadSha:$s}}' |
    python3 "$here/shell-guard.py" "$mode")
  want=allow
  [[ $mode == pr-merge ]] && want=deny
  got=allow
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null 2>&1 && got=deny
  if [[ $got != "$want" ]]; then
    fail=$((fail + 1))
    printf 'FAIL shell-guard.py %s: a merge payload with no cwd wanted %s, got: %s\n' "$mode" "$want" "$out"
  else
    pass=$((pass + 1))
  fi
done
popd >/dev/null
rm -f "$mdir/sha-$other"
popd >/dev/null
rm -rf "$mrepo"

# Unreadable stdin must deny in every mode but has-pr-create, which answers
# with an exit code and whose sibling hook on the same matcher denies.
for mode in pr-merge executor attribution host-switch; do
  out=$(printf '' | python3 "$here/shell-guard.py" "$mode")
  if jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null 2>&1; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL shell-guard.py %s: unreadable stdin must deny, got: %s\n' "$mode" "$out"
  fi
done
printf '' | python3 "$here/shell-guard.py" has-pr-create >/dev/null 2>&1
if [[ $? -ne 0 ]]; then pass=$((pass + 1)); else
  fail=$((fail + 1))
  echo 'FAIL shell-guard.py has-pr-create: unreadable stdin must not report a pull request create'
fi

# `gh pr -R o/r create` must not get past the create gate either: the same
# flag-between-words hole was in is_pr_create.
for cmd in 'gh pr create --title t' 'gh pr -R o/r create --title t' 'gh pr --repo o/r create --title t'; do
  python3 "$here/shell-guard.py" has-pr-create >/dev/null 2>&1 <<<"$(jq -n --arg c "$cmd" '{tool_input:{command:$c}}')"
  if [[ $? -eq 0 ]]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL has-pr-create did not see a pull request create in: %s\n' "$cmd"
  fi
done

# settings.json and MCP_TEXT_TOOLS must name the same tools: a name in one
# only turns the gate off with every test still green.
settings="$here/../settings.json"
if [[ -f $settings ]]; then
  pick='[.hooks.PreToolUse[] | select(.matcher | startswith("mcp__t3-code__")) | select([.hooks[].command | select(contains("shell-guard.py attribution"))] | length > 0) | .matcher]'
  matcher=$(jq -r "$pick | first // \"\"" "$settings")
  if [[ $(jq -r "$pick | length" "$settings") == 1 ]]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    echo 'FAIL settings.json must hold exactly one mcp__t3-code__ matcher that runs the attribution scan'
  fi
  in_settings=$(sed -E 's/^mcp__t3-code__\(//; s/\)$//' <<<"$matcher" | tr '|' '\n' | sed 's/^/mcp__t3-code__/' | sort)
  in_python=$(python3 -c "
import re, pathlib
src = pathlib.Path('$here/shell-guard.py').read_text()
body = re.search(r'MCP_TEXT_TOOLS = \{(.*?)\}', src, re.S).group(1)
print('\n'.join(sorted(re.findall(r'\"([^\"]+)\"', body))))
")
  if [[ $in_settings == "$in_python" && -n $in_settings ]]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL tool lists differ or are empty.\nsettings.json:\n%s\nshell-guard.py:\n%s\n' "$in_settings" "$in_python"
  fi

  # Naming the tools is not enough: both gates must still run for them.
  for want in require-adversarial-review.sh "shell-guard.py attribution"; do
    if jq -e --arg w "$want" --arg m "$matcher" \
      '[.hooks.PreToolUse[] | select(.matcher == $m) | .hooks[].command | select(contains($w))] | length > 0' \
      "$settings" >/dev/null; then
      pass=$((pass + 1))
    else
      fail=$((fail + 1))
      printf 'FAIL the MCP matcher in settings.json does not run %s\n' "$want"
    fi
  done
  if jq -e '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(contains("host-switch,attribution"))] | length > 0' \
    "$settings" >/dev/null; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo 'FAIL the Bash matcher in settings.json does not run shell-guard.py host-switch,attribution'
  fi

  # The marker folder is a convention in three files. A rename in one of them
  # would leave a gate reading an empty folder, which is an allow for the
  # create gate and a deny for every merge.
  mdir=$(python3 -c "
import re, pathlib
print(re.search(r'MARKER_DIR = \"([^\"]+)\"', pathlib.Path('$here/shell-guard.py').read_text()).group(1))
")
  mok=1
  for f in "$here/require-adversarial-review.sh" "$here/../skills/adversarial-review/SKILL.md"; do
    [[ -f $f ]] && grep -q "/$mdir" "$f" || mok=0
  done
  if [[ $mok == 1 && -n $mdir ]]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL the marker folder (%s) is not named in every file that uses it\n' "$mdir"
  fi

  # The merge gate runs on two matchers, and nothing above would notice if
  # either disappeared: with the Bash mode list cut back to
  # "host-switch,attribution" and the pull_request_merge block deleted, the
  # whole suite still passed, with every merge path ungated.
  if jq -e '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(contains(",pr-merge"))] | length > 0' \
    "$settings" >/dev/null; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo 'FAIL the Bash matcher in settings.json does not run shell-guard.py with pr-merge'
  fi
  if [[ $(jq -r '[.hooks.PreToolUse[] | select(.matcher == "mcp__t3-code__pull_request_merge") | select([.hooks[].command | select(contains("shell-guard.py pr-merge"))] | length > 0)] | length' "$settings") == 1 ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo 'FAIL settings.json must hold exactly one mcp__t3-code__pull_request_merge matcher that runs shell-guard.py pr-merge'
  fi

  # The same drift check for the Executor matcher. Its two alternations must
  # name what shell-guard.py gates: a server or a tool that only one side
  # knows leaves that path ungated with every test above still green.
  ematcher=$(jq -r '[.hooks.PreToolUse[].matcher | select(startswith("mcp__(claude_ai_Executor"))] | first // ""' "$settings")
  e_settings=$(sed -E 's/^mcp__\(//; s/\)__\(/ /; s/\)$//' <<<"$ematcher" | tr ' |' '\n\n' | sort)
  e_python=$(python3 -c "
import re, pathlib
src = pathlib.Path('$here/shell-guard.py').read_text()
out = []
for name in ('EXECUTOR_SERVERS', 'EXECUTOR_TOOLS'):
    body = re.search(name + r' = \((.*?)\)', src, re.S).group(1)
    out += re.findall(r'\"([^\"]+)\"', body)
print('\n'.join(sorted(out)))
")
  if [[ $e_settings == "$e_python" && -n $e_settings ]]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL executor lists differ or are empty.\nsettings.json:\n%s\nshell-guard.py:\n%s\n' "$e_settings" "$e_python"
  fi
  if jq -e --arg m "$ematcher" \
    '[.hooks.PreToolUse[] | select(.matcher == $m) | .hooks[].command | select(contains("shell-guard.py executor"))] | length > 0' \
    "$settings" >/dev/null; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo 'FAIL the Executor matcher in settings.json does not run shell-guard.py executor'
  fi
else
  fail=$((fail + 1))
  printf 'FAIL settings.json not found at %s\n' "$settings"
fi

# stop-check.sh
repo=$(mktemp -d)
export TMPDIR=$(mktemp -d)
g() { git -C "$repo" -c user.name=t -c commit.gpgsign=false "$@"; }
g init -q
g config user.email t@t
g commit -q --allow-empty -m init
stop() { # session, active, expected exit, label
  local rc
  jq -n --arg s "$1" --arg d "$repo" --argjson a "$2" '{session_id: $s, cwd: $d, stop_hook_active: $a}' |
    bash "$here/stop-check.sh" >/dev/null 2>&1
  rc=$?
  if [[ $rc == "$3" ]]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL stop-check: %s, expected exit %s, got %s\n' "$4" "$3" "$rc"
  fi
}
stop s1 false 0 "no scripts/check.sh"
mkdir -p "$repo/scripts"
printf '#!/bin/sh\ntest -f "$PWD/ok"\n' >"$repo/scripts/check.sh"
chmod +x "$repo/scripts/check.sh"
echo x >"$repo/work.txt"
stop s0 false 0 "check.sh not tracked by git"
rm "$repo/work.txt"
g add -A && g commit -q -m check
echo x >"$repo/work.txt"
stop s0 false 0 "no origin remote"
g remote add origin https://github.com/someone-else/repo.git
stop s0 false 0 "origin owner not trusted"
g remote set-url origin git@github.com:jaspermayone/repo.git
rm "$repo/work.txt"
g update-ref refs/remotes/origin/main HEAD
stop s1 false 0 "clean tree, all commits on a remote"
g commit -q --allow-empty -m local
stop s9 false 2 "clean tree, a commit on no remote"
g update-ref refs/remotes/origin/main HEAD
echo x >"$repo/work.txt"
stop s1 false 2 "dirty tree, check fails"
stop s1 true 0 "stops again with no change: allowed"
stop s1 false 0 "next turn, still no change: allowed"
echo y >>"$repo/work.txt"
stop s1 true 2 "changed and still failing"
echo z >>"$repo/work.txt"
stop s1 true 2 "third failure"
echo w >>"$repo/work.txt"
stop s1 true 0 "fourth failure: past the cap, stop allowed"
echo v >>"$repo/work.txt"
touch "$repo/ok"
stop s1 true 0 "past the cap, a fixed tree passes"
stop s2 false 0 "same tree passed before"
git -C "$repo" -c user.name=x -c user.email=fork@example.com -c commit.gpgsign=false commit -q --allow-empty -m "fork commit"
rm -f "$repo/ok"
echo u >>"$repo/work.txt"
stop s3 false 0 "a commit by someone else is not on origin: no run"
g remote set-url origin https://evil.example/github.com/jaspermayone/repo.git
g update-ref refs/remotes/origin/main HEAD
stop s3 false 0 "origin is not github.com"
rm -rf "$repo" "$TMPDIR"
export TMPDIR=$base_tmp

# phial-brief.sh, with a stub phial-client that logs its arguments.
stub=$(mktemp -d)
export TMPDIR=$(mktemp -d)
cat >"$stub/phial-client" <<'STUB'
#!/bin/sh
echo "$@" >>"$STUB_LOG"
[ "$STUB_FAIL" = 1 ] && exit 1
awk 'BEGIN { for (i = 0; i < 400; i++) printf "- phial line %03d with some padding text\n", i }'
STUB
chmod +x "$stub/phial-client"
export STUB_LOG="$stub/log"
brief() { # session, prompt, expected (none|some), label
  local out
  out=$(jq -n --arg s "$1" --arg p "$2" '{session_id: $s, prompt: $p, cwd: "/"}' | PATH="$stub:$PATH" bash "$here/phial-brief.sh")
  local got=none
  [[ -n $out ]] && got=some
  if [[ $got == "$3" ]]; then pass=$((pass + 1)); else
    fail=$((fail + 1))
    printf 'FAIL phial-brief: %s, expected %s, got %s\n' "$4" "$3" "$got"
  fi
  last=$out
}
brief b1 'yes' none "short reply"
brief b1 '/clear' none "slash command"
brief b1 '<task-notification> agent finished its work' none "harness text"
[[ ! -s $STUB_LOG ]] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL phial-brief: stub called for a skipped prompt"; }
STUB_FAIL=1 brief b1 'fix the dns sync for alastor please' none "phial-client fails"
brief b1 'fix the dns sync for alastor please' some "first real prompt"
len=$(jq -r '.hookSpecificOutput.additionalContext | length' <<<"$last")
((len <= 6200)) && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL phial-brief: context is $len characters"; }
grep -q -- '--dir / -- fix the dns' "$STUB_LOG" && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL phial-brief: arguments: $(tail -1 "$STUB_LOG")"; }
brief b1 'now do the second part of the task' none "second prompt of the session"
brief b2 '- fix the four things please' some "prompt that starts with a dash"
rm -rf "$stub" "$TMPDIR"
export TMPDIR=$base_tmp

printf '%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
