#!/usr/bin/env bash
# Run one read-only opencode reviewer on a clean copy of the repo.
# Usage: opencode-reviewer.sh <model> <repo> <tmp> <out-file>
#
# The brief is read from <tmp>/brief.md and the diff from <tmp>/change.diff.
#
# The reviewer never sees the real checkout. It gets a copy of the tracked
# files as they are in the working tree, without symlinks, files that use a git
# filter (git-crypt and similar), and *.age files. Ignored files, untracked
# files and .git are not in the copy. Untracked files reach the reviewer only
# through change.diff, so the caller must keep secrets out of it.
#
# The reviewer has only the read, grep, glob and list tools, and outside the
# copy it can read nothing. The diff is copied to .council/change.diff in the
# copy. No project config, global plugins, language servers, Claude Code
# instructions or skills are loaded.
#
# Each run has its own opencode database, so several reviewers can run at the
# same time. When a reviewer is still reading at the time limit, the script
# stops it and continues the same session with no tools, so the reviewer
# writes its review from what it read. That review is partial, and
# <out-file>.err says so.
#
# Exit 0 only when the reviewer wrote a review to <out-file>. On any failure the
# reason is in <out-file>.err and the exit status is not 0. Warnings on a
# successful run are also in <out-file>.err.
set -euo pipefail

model=$1 repo=$2 tmp_arg=$3 out=$4
err="$out.err"

[[ -d $(dirname "$out") ]] || { echo "reviewer failed: no directory for $out" >&2; exit 1; }
: >"$err"

fail() {
  echo "reviewer failed: $*" | tee -a "$err" >&2
  exit 1
}
warn() {
  echo "warning: $*" | tee -a "$err" >&2
}

for c in opencode jq git timeout tar perl; do
  command -v "$c" >/dev/null || fail "$c is not installed"
done
tmp=$(cd "$tmp_arg" && pwd -P) || fail "no such directory: $tmp_arg"

# The Macs run opencode 2 (brew) and luna runs opencode 1 (nixpkgs). They
# differ in flags and in config format. "opencode --version" prints
# "1.18.4" or "opencode v2.6.6".
version=$(opencode --version 2>/dev/null) || version=
[[ $version =~ ([0-9]+)\.[0-9]+ ]] || fail "could not read the opencode version from '$version'"
major=${BASH_REMATCH[1]}
case $major in
  1 | 2) ;;
  *) fail "this script supports opencode 1 and 2, not '$version'" ;;
esac

# Quota cooldown. Free models share quota pools: every opencode "-free" model
# draws from one pool, and every OpenRouter ":free" model from one daily
# account cap. When a provider refuses, the script writes a file here with the
# epoch second when the pool or model may work again. Later runs skip it at
# once and do not spend a fallback on it. Delete a file to try again sooner.
cooldown=${XDG_CACHE_HOME:-$HOME/.cache}/adversarial-review/cooldown
case $model in
  opencode/*-free) pool=opencode-free ;;
  openrouter/*:free) pool=openrouter-free ;;
  # Gemini API limits count per model, so a refusal cools only that model.
  *) pool= ;;
esac
model_key=model-${model//[^A-Za-z0-9._-]/_}
for key in $pool $model_key; do
  until=$(cat "$cooldown/$key" 2>/dev/null) || continue
  [[ $until =~ ^[0-9]+$ ]] || continue
  if ((until > $(date +%s))); then
    fail "skipped: quota cooldown for $key until $(date -d "@$until" '+%Y-%m-%d %H:%M' 2>/dev/null || date -r "$until" '+%Y-%m-%d %H:%M'); delete $cooldown/$key to try sooner"
  fi
done
# cool <key> <seconds>. Never stops the script: a cache that cannot be
# written only loses the skip. Write and rename, so a parallel seat never reads
# a half-written file.
cool() {
  local f="$cooldown/$1"
  { mkdir -p "$cooldown" && echo $(($(date +%s) + $2)) >"$f.$$" && mv -f "$f.$$" "$f"; } 2>/dev/null ||
    warn "could not write the quota cooldown $f"
}
[[ -s $tmp/brief.md ]] || fail "missing $tmp/brief.md"
[[ -e $tmp/change.diff ]] || fail "missing $tmp/change.diff"
top=$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null) || fail "not a git checkout: $repo"

# Build the clean copy outside <tmp>, and remove it on exit or on a signal.
work=$(cd "$(mktemp -d)" && pwd -P)
# A private opencode database, outside the copy so the reviewer cannot read it.
# Two runs that share the default database fail with "database is locked", and
# the wrap-up below needs the session of this run only.
state=$(cd "$(mktemp -d)" && pwd -P)
export OPENCODE_DB="$state/opencode.db"
# Marks the start of this run. A cooldown file newer than it was written by a
# parallel run while this one ran, and a success here must not clear it.
touch "$state/start"
# opencode runs in the background below. Stop it on a signal, or it keeps
# running in the deleted copy and uses provider quota after the caller moved on.
pid=
trap 'rm -rf "$work" "$state" "$out.wrapup"' EXIT
trap '[[ -z $pid ]] || kill "$pid" 2>/dev/null || true; exit 143' TERM
trap '[[ -z $pid ]] || kill "$pid" 2>/dev/null || true; exit 130' INT
trap '[[ -z $pid ]] || kill "$pid" 2>/dev/null || true; exit 129' HUP

# Tracked files that still exist in the working tree and use no git filter
# other than lfs. check-attr -z prints: path NUL attribute NUL value NUL.
git -C "$top" ls-files -z |
  git -C "$top" check-attr -z --stdin filter |
  while IFS= read -r -d '' path && IFS= read -r -d '' _ && IFS= read -r -d '' value; do
    case $value in unspecified | unset | lfs) ;; *) continue ;; esac
    if [[ -f $top/$path && ! -L $top/$path ]]; then printf '%s\0' "$path"; fi
  done |
  tar -C "$top" --null --no-recursion -T - -cf - | tar -x -C "$work" || fail "could not copy the repo"
find "$work" \( -type l -o -name '*.age' -o -name '*.age.*' \) -delete

# The diff goes inside the copy, so the reviewer needs no access outside it and
# cannot read the other reviewers' output in <tmp>.
# The spec goes in too, when the caller wrote one: the sandbox denies reads
# in <tmp>.
mkdir -p "$work/.council"
cp "$tmp/change.diff" "$work/.council/change.diff"
if [[ -f $tmp/spec.md ]]; then cp "$tmp/spec.md" "$work/.council/spec.md"; fi

# Give every run an empty config folder. The global config holds plugins, MCP
# servers and instructions, and opencode 1 refuses a config with keys that only
# opencode 2 knows. OPENCODE_CONFIG_DIR and XDG_CONFIG_HOME are both needed:
# each version reads a different one for the global folder.
cfg_dir="$state/config"
mkdir -p "$cfg_dir"
export OPENCODE_CONFIG_DIR="$cfg_dir" XDG_CONFIG_HOME="$cfg_dir"
# --pure (opencode 1): no plugins. --standalone (opencode 2): start a private
# server for this run. Without it (or --server, below), "opencode run" sends
# the work to the user's background service, which runs outside the sandbox
# with the user's config.
if [[ $major -ge 2 ]]; then
  isolate=(--standalone)
  run_flags=()
else
  isolate=(--pure)
  run_flags=(--dir "$work")
fi

perm=$(jq -n '{
  "*": "deny",
  "read": "allow",
  "grep": "allow",
  "glob": "allow",
  "list": "allow",
  "external_directory": "deny"
}') || fail "could not build the permission JSON"

# Put the rules at the top level and on the plan agent, so that no agent-level
# default (for example plan's "question": "allow") can loosen them. Turn off
# language servers: they can download servers and run build scripts.
# Cap the agent at 15 tool turns. Each turn is one request against a free quota
# pool and sends the whole context again, so
# cost grows with the square of the turn count, and on some providers a
# cached token costs almost as much as a new one. After the cap, opencode makes the
# model write its answer.
# opencode 2 has no OPENCODE_PERMISSION, and its rules are an ordered list where
# the last match wins. Its read tool also lists directories.
if [[ $major -eq 1 ]]; then export OPENCODE_PERMISSION="$perm"; fi
config() {
  if [[ $major -ge 2 ]]; then
    jq -n --argjson p "$perm" --argjson s "$1" '
      ($p | to_entries | map({action: .key, resource: "*", effect: .value})) as $rules
      | {permissions: $rules, agents: {plan: {permissions: $rules, steps: $s}}}'
    return
  fi
  jq -n --argjson p "$perm" --argjson s "$1" '{lsp: false, permission: $p, agent: {plan: {permission: $p, steps: $s}}}'
}
# The OS sandbox. opencode's permission rules above are opencode's own
# promise; srt (anthropics/sandbox-runtime, the sandbox Claude Code uses) makes
# the OS keep it. The seat reads the copy and this run's state (which holds
# the key of its own provider), and in the places that hold
# other people's data it reads nothing else: $HOME and every other home, the
# agenix secrets, the temp folders (other seats' copies and output, Claude
# Code's task output), and mounted volumes. System paths (/nix/store,
# /System, /usr) stay readable, because opencode runs from them. It writes only
# this run's state, and it reaches
# the model providers and nothing else. COUNCIL_SANDBOX=0 runs without it, for
# a machine where srt does not work.
sandbox=() launcher=(opencode) port=
if [[ ${COUNCIL_SANDBOX:-1} != 0 ]]; then
  command -v srt >/dev/null || fail "srt (sandbox-runtime) is not installed; set COUNCIL_SANDBOX=0 to run without the OS sandbox"
  # opencode's data, state and cache go to this run's own folders, with a
  # copy of auth.json and of the cache (the models.dev catalogue and the
  # provider packages, about 30 MB). A seat then cannot change the shared
  # auth.json, plant code in the shared cache that the next opencode run
  # loads, or race another seat's package install.
  xdg="$state/xdg"
  mkdir -p "$xdg/data/opencode" "$xdg/state" "$xdg/cache" "$state/tmp"
  # The seat can read its copy of auth.json, and so can the model through a
  # prompt injection in the diff. Copy only the key of this model's provider,
  # so one seat can expose one key at most.
  # opencode 2 keeps logins in its database and imports auth.json only once,
  # so a key from a later login is only in the database. Write that key as an
  # auth.json, which the private database of this run then imports.
  provider=${model%%/*}
  store="$HOME/.local/share/opencode/opencode.db"
  if [[ $major -ge 2 && -f $store && $provider =~ ^[a-z0-9-]+$ ]] && command -v sqlite3 >/dev/null; then
    (umask 077 && sqlite3 -readonly "$store" "
      SELECT json_object('$provider', json_object('type', 'api', 'key', json_extract(value, '\$.key')))
      FROM credential WHERE integration_id = '$provider' AND json_extract(value, '\$.type') = 'key'
      ORDER BY coalesce(active, 0) DESC, time_updated DESC LIMIT 1" >"$xdg/data/opencode/auth.json") 2>>"$err" ||
      warn "could not read the key of $provider from opencode's database, so this run uses auth.json"
  fi
  if [[ ! -s $xdg/data/opencode/auth.json && -f $HOME/.local/share/opencode/auth.json ]]; then
    (umask 077 && jq --arg p "${model%%/*}" 'with_entries(select(.key == $p))' \
      "$HOME/.local/share/opencode/auth.json" >"$xdg/data/opencode/auth.json") ||
      fail "could not copy opencode's auth.json"
  fi
  if [[ $provider != opencode ]] && ! grep -qs '"key"' "$xdg/data/opencode/auth.json"; then
    warn "opencode has no key for $provider; run: opencode auth login"
  fi
  if [[ -d $HOME/.cache/opencode ]]; then
    cp -R "$HOME/.cache/opencode" "$xdg/cache/opencode" || fail "could not copy opencode's cache"
  fi
  # opencode 2 is a client and a server that talk over a local port, and srt
  # on macOS blocks local ports. Do not set allowLocalBinding: in srt 0.0.52 it
  # also lets a process connect to any IP address past the domain list (tested
  # 2026-12-22). srt opens exactly one local port for a SOCKS proxy that the
  # caller runs, so name the server's port there. opencode uses the HTTP proxy
  # of srt for the providers, which still filters by domain. --standalone picks
  # a random port, so a launcher in the sandbox starts the server itself.
  if [[ $major -ge 2 && $(uname) == Darwin ]]; then
    port=$(perl -MIO::Socket::INET -e 'my $s = IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1") or exit 1; print $s->sockport') ||
      fail "could not find a free local port"
    OPENCODE_PASSWORD=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
    export OPENCODE_PASSWORD
    isolate=(--server "http://127.0.0.1:$port")
    launcher=(bash "$state/launch.sh" "$port" "$state")
    cat >"$state/launch.sh" <<'LAUNCH'
# launch.sh <port> <state> <opencode arguments...>
port=$1 state=$2
shift 2
: >"$state/serve.out"
opencode serve --hostname 127.0.0.1 --port "$port" --print-logs --log-level error </dev/null >"$state/serve.out" &
server=$!
trap 'kill "$server" 2>/dev/null; wait "$server" 2>/dev/null' EXIT
for _ in {1..150}; do
  grep -q 'server listening' "$state/serve.out" && break
  kill -0 "$server" 2>/dev/null || break
  sleep 0.2
done
grep -q 'server listening' "$state/serve.out" || { echo "the opencode server did not start" >&2; exit 1; }
opencode "$@"
LAUNCH
  fi
  # This run's own temp folder: srt sets TMPDIR to /tmp/claude-<uid>, which
  # holds Claude Code's task output.
  jq -n --argjson port "${port:-null}" --arg home "$HOME" --arg work "$work" --arg state "$state" '{
      network: ({
        # models.dev: the model catalogue that opencode reads at start.
        allowedDomains: [
          "opencode.ai", "*.opencode.ai",
          "openrouter.ai", "*.openrouter.ai",
          "generativelanguage.googleapis.com",
          "models.dev"
        ],
        deniedDomains: []
      } + if $port then {socksProxyPort: $port} else {} end),
      filesystem: {
        denyRead: [
          $home, "/Users", "/home", "/root", "/Volumes", "/mnt", "/media",
          "/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp",
          "/var/folders", "/private/var/folders",
          "/run/agenix", "/run/agenix.d", "/private/var/run/agenix.d", "/run/secrets"
        ],
        allowRead: [$work, $state],
        allowWrite: [$state],
        denyWrite: []
      }
    }' >"$state/srt.json" || fail "could not build the srt settings"
  sandbox=(srt --settings "$state/srt.json" env "TMPDIR=$state/tmp" "XDG_DATA_HOME=$xdg/data" "XDG_STATE_HOME=$xdg/state" "XDG_CACHE_HOME=$xdg/cache")
fi

export OPENCODE_DISABLE_PROJECT_CONFIG=1
export OPENCODE_DISABLE_AUTOUPDATE=1
export OPENCODE_DISABLE_LSP_DOWNLOAD=1
# Do not send ~/.claude/CLAUDE.md or ~/.claude/skills to the provider.
export OPENCODE_DISABLE_CLAUDE_CODE=1

note="Your working directory is a read-only copy of the repo under review, at its root. Paths in the brief are relative to your working directory. The full diff is at .council/change.diff, and the spec, if there is one, at .council/spec.md. Never read an absolute path: you have no access outside your working directory. Files that git ignores and untracked files are not in the copy: new untracked files appear only in the diff, so do not report them as missing. Related repos named in the brief are not readable by you; ignore them."

# Close stdin: `opencode run` waits for it to close
# when it is not a terminal. Stop a reviewer's reading after 10 minutes (good
# reviewers finish in 1 to 4, slow free models need more), and kill it 15
# seconds later if it ignores the stop signal. COUNCIL_TIMEOUT overrides the
# limit in seconds. The wrap-up after a stop gets 3 more minutes: a slow model
# took close to 2 to write a long review in a test.
limit=${COUNCIL_TIMEOUT:-600}
wrapup=180
# timeout 0 means no limit, so accept only a positive number of seconds.
[[ $limit =~ ^[1-9][0-9]*$ ]] || fail "COUNCIL_TIMEOUT must be a positive number of seconds, not '$limit'"
# Point the brief's absolute paths at the copy. Some models ignore the note
# above, read the absolute path, get a permission error, and retry it until
# the turn cap.
# Replace a path only where it ends at a path boundary, so a sibling such as
# /x/infra-api is not changed when the repo is /x/infra. Only absolute paths.
brief=$(
  DIFF1="$tmp_arg/change.diff" DIFF2="$tmp/change.diff" SPEC1="$tmp_arg/spec.md" SPEC2="$tmp/spec.md" P1="$top" P2="$repo" perl -0pe '
    for my $d (@ENV{qw(DIFF1 DIFF2)}) { next unless $d =~ m{^/}; s{\Q$d\E}{.council/change.diff}g }
    for my $d (@ENV{qw(SPEC1 SPEC2)}) { next unless $d =~ m{^/}; s{\Q$d\E}{.council/spec.md}g }
    for my $p (@ENV{qw(P1 P2)}) {
      (my $q = $p) =~ s{/+$}{};
      next unless $q =~ m{^/.};
      s{(?<![\w.\-/])\Q$q\E(?=/|[\s"'"'"'`),:;]|\.(?:\s|$)|$)}{.}g;
    }' "$tmp/brief.md"
) || fail "could not rewrite the paths in the brief"

# opencode 1 takes the log level in upper case, opencode 2 in lower case.
log_level=ERROR
if [[ $major -ge 2 ]]; then
  log_level=error
  # The private server of --standalone reads its level from here, not the flag.
  export OPENCODE_LOG_LEVEL=error
fi
# --print-logs with the error level puts provider errors in the .err file. Without
# it, a model whose free quota is used up fails in silence: opencode retries
# the call until the time limit, and the reviewer only shows "timed out" after
# 10 minutes. The loop below watches the log and stops the run as soon as the
# provider refuses it, so the caller can start the next fallback at once.
refused='Free usage limit reached|free-models-per-day|rate-limited upstream|RESOURCE_EXHAUSTED|AI_RetryError'
# opencode 2 shows only the message of a Gemini refusal, not its status. It also
# retries for a minute or more before it gives up, so attempt 4 counts as a
# refusal.
refused+='|exceeded your current quota|Resource has been exhausted|retrying \(attempt [4-9]'

# run <seconds> <steps> <dest> <opencode run arguments...>
# Sets status to the exit status and quota to 1 when the provider refused.
# Look for a refusal only in the log lines of this run, so a refusal that the
# first run logged as it timed out does not stop the wrap-up.
run() {
  local secs=$1 steps=$2 dest=$3 from cfg
  shift 3
  status=0 quota=0 ended=
  from=$(($(wc -c <"$err") + 1))
  # Build the config first: a failed substitution in a prefix assignment does
  # not stop the script, and opencode would run without the step cap.
  cfg=$(config "$steps") || fail "could not build the opencode config"
  # Start in the copy: under srt the caller's directory can be one that
  # opencode may not read, and it fails at start on process.cwd(). exec keeps
  # $! the pid of timeout, which the loop below watches and stops.
  (cd "$work" && OPENCODE_CONFIG_CONTENT=$cfg \
    exec timeout -k 15 "$secs" ${sandbox[@]+"${sandbox[@]}"} "${launcher[@]}" run "${isolate[@]}" --print-logs --log-level "$log_level" --agent plan ${run_flags[@]+"${run_flags[@]}"} -m "$model" \
    "$@") </dev/null >"$dest" 2>>"$err" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if errors "$from" | grep -Eq "$refused"; then
      quota=1
      kill "$pid" 2>/dev/null || true
      break
    fi
    sleep 2
  done
  wait "$pid" || status=$?
  pid=
  if [[ $quota -eq 0 && $status -ne 0 && $status -ne 124 && $status -ne 137 ]]; then ended=1; fi
  # A refusal logged just before opencode exited is not seen by the loop.
  if [[ $quota -eq 0 && $status -ne 0 && $status -ne 124 && $status -ne 137 ]] && errors "$from" | grep -Eq "$refused"; then quota=1; fi
  if [[ $quota -ne 0 ]]; then
    # Pick the cause by priority, not by position: opencode can log a generic
    # AI_RetryError before the line that names the quota.
    local why=AI_RetryError p
    for p in 'Free usage limit reached' free-models-per-day 'rate-limited upstream' RESOURCE_EXHAUSTED 'exceeded your current quota' 'Resource has been exhausted' 'retrying (attempt'; do
      if errors "$from" | grep -qF "$p"; then
        why=$p
        break
      fi
    done
    case $why in
      # opencode does not say when its free quota comes back. 1 hour is a
      # guess; a run after that tries again and writes a new cooldown if needed.
      'Free usage limit reached') [[ -z $pool ]] || cool "$pool" 3600 ;;
      # OpenRouter's daily cap for :free models resets at 00:00 UTC.
      free-models-per-day) [[ -z $pool ]] || cool "$pool" $((86400 - $(date -u +%s) % 86400)) ;;
      # The upstream provider of one model is busy. Other models still work.
      'rate-limited upstream') cool "$model_key" 900 ;;
      # Gemini returns this for its per-minute and its per-day limits alike,
      # so wait only a short time.
      RESOURCE_EXHAUSTED | 'exceeded your current quota' | 'Resource has been exhausted') cool "$model_key" 600 ;;
    esac
    if [[ $why == 'retrying (attempt' ]]; then why='it still failed after 3 tries'; fi
    fail "provider refused the model: $why"
  fi
}
# The log lines of this run that opencode wrote as errors. The .err file also
# holds the reviewer's tool calls, such as a grep for "AI_RetryError" in the
# code under review, so never match the refusal text in the whole file.
# opencode's log lines carry level=ERROR as a field. The tool call lines start
# with an escape code, so drop those first. opencode 2 does not log a retry: it
# prints "! retrying (attempt N): <provider message>". When a run fails, its
# last "Error:" line gives the reason. A failed tool call prints the same kind
# of line, with text from the code under review, so use that line only after
# the run exited with an error ("ended"), and only when no step or tool call
# came after it.
errors() {
  tail -c +"$1" "$err" | grep -av $'^\e' | grep -aE '(^|[[:space:]])level=ERROR([[:space:]]|$)' || true
  if [[ $major -ge 2 ]]; then
    tail -c +"$1" "$err" | grep -aE $'^(\e\\[[0-9;]*m)*! (\e\\[[0-9;]*m)*retrying \\(attempt ' || true
    if [[ -n $ended ]]; then
      tail -c +"$1" "$err" | grep -aE $'^(\e\\[[0-9;]*m)*(Error: |> plan |(!|→|✗|✱) )' | tail -n 1 | grep -a 'Error: ' || true
    fi
  fi
}
timed_out() { [[ $status -eq 124 || $status -eq 137 ]]; }

# The prompt goes in a file in the copy, not on the command line: on macOS srt
# quotes argv twice for sandbox-exec, and the second layer turns every "!" in
# the brief or the diff excerpts into "\!".
printf '%s\n\n%s\n' "$note" "$brief" >"$work/.council/prompt.md"
run "$limit" 15 "$out" "Read the file .council/prompt.md in your working directory. It is your full task. Follow it exactly."
# Without its own database, a run shares the default one, and two seats that run
# at the same time can fail with "database is locked".
[[ -e $OPENCODE_DB ]] || warn "opencode did not use OPENCODE_DB, so this run used the shared database; run the seats one after the other"

# Free models are slow, and many are still reading at the limit. Do not lose
# that reading: continue the same session with one step, which gives the model
# no tools, and have it write the review from what it read.
if timed_out; then
  # In a shared database the newest session can belong to another reviewer, so
  # continue a session only from this run's own database.
  [[ -e $OPENCODE_DB ]] || fail "timed out after $limit seconds, and with the shared database the session of this run is not known"
  # session list shows only the sessions of the project in the current
  # directory, so list from the copy, where this run's session belongs.
  sid=$(cd "$work" && timeout -k 5 30 ${sandbox[@]+"${sandbox[@]}"} "${launcher[@]}" session list "${isolate[@]}" --format json -n 1 </dev/null 2>>"$err" | jq -r '.[0].id // empty') || sid=
  [[ -n $sid ]] || fail "timed out after $limit seconds, and there is no session to continue"
  warn "partial review: the reviewer still read files after $limit seconds, so it wrote the review from what it read by then"
  # Write the wrap-up to its own file. A failed wrap-up leaves the text of the
  # first run in <out-file>, for debugging only: the caller reads only the .err.
  # The wrap-up runs with no tools, so it cannot read a file. Keep this text
  # free of quotes and "!": srt on macOS quotes argv again.
  run "$wrapup" 1 "$out.wrapup" --session "$sid" \
    "Your time to read is over. Do not call any tools. Write your review now from what you already read, in the format the brief asks for: each finding with file:line, severity, a concrete failure scenario and a fix. Then list the files you planned to read but did not. End with one line: Score: N/10."
  ! timed_out || fail "timed out after $limit seconds, and the wrap-up timed out after $wrapup seconds"
  [[ $status -eq 0 ]] || fail "timed out after $limit seconds, and the wrap-up exited with status $status"
  mv "$out.wrapup" "$out"
  partial=1
fi

[[ $status -eq 0 ]] || fail "opencode exited with status $status"
grep -q '[^[:space:]]' "$out" || fail "empty output"
# opencode tells the model when it reached the step cap. The answer then rests
# on less reading than the model wanted. opencode 2 does not print that, but it
# prints one "> plan" line for each step.
capped() {
  if [[ $major -ge 2 ]]; then
    [[ $(grep -ac '^> plan ' "$err") -ge 15 ]]
  else
    grep -q 'Maximum steps for this agent have been reached' "$out"
  fi
}
if [[ -z ${partial:-} ]] && capped; then
  warn "partial review: the reviewer reached the 15-step cap, so it wrote the review from what it read by then"
fi
# A reply with no score is a reviewer that stalled, asked for input or hit the
# turn cap without reading the code. It is not a review.
# Accept markdown around the score: **Score:** 7/10, Score: **7**/10, score: 7/10.
tr -d '*_' <"$out" | grep -Ei 'score[[:space:]]*:?[[:space:]]*[0-9]+[[:space:]]*/[[:space:]]*10' >/dev/null ||
  fail "no score line in the output"
# The model worked, so its quota is back: clear any cooldown that a guess left.
for key in $pool $model_key; do
  [[ ! -e $cooldown/$key || $cooldown/$key -nt $state/start ]] || rm -f "$cooldown/$key" 2>/dev/null || true
done
