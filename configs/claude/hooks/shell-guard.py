#!/usr/bin/env python3
"""PreToolUse hook (Bash) with a shell-aware command scanner.

Usage, with the hook JSON on stdin:
  shell-guard.py host-switch   deny commands that switch or deploy a host
  shell-guard.py attribution   deny agent attribution in commit and GitHub text
  shell-guard.py host-switch,attribution   both, in one process (settings.json)
  shell-guard.py has-pr-create exit 0 if the call opens a pull request, else 1
                               (used by require-adversarial-review.sh)
  shell-guard.py executor      deny GitHub access through the Executor tools
  shell-guard.py pr-merge      deny a merge whose head commit has no review

The attribution mode also reads the MCP tools that post GitHub text without a
shell, such as T3 Code's own pull request and issue tools (MCP_TEXT_TOOLS).
There is no command to parse there, so it scans every string in the call's
input.

Why a scanner: the permission deny rules in settings.json match the command
text only, so `sh -c 'nrs'` or `sudo -u root nrs` gets past them, and a split
on `;` or `|` that ignores quotes denies `git commit -m "fix(deploy): x"`.
This scanner reads the command with shell quoting rules, so quoted words and
heredoc bodies that are data (a commit message, a file) are not commands. It
looks at every command position, and it follows the code that a command
runs: `sh -c`, `eval`, `$(...)`, backticks, `<(...)`, `ssh host ...`,
`su -c`, `env -S`, `nix develop -c`, `nix-shell --run`, `find -exec`, a
heredoc or here-string fed to a shell, and `echo ... | sh`.

It is a guard against mistakes, not a sandbox: a determined command can still
hide a call (python3 -c, an encoded string, a script file, `bash <(...)`). The deny rules and
the auto mode classifier are the other layers.
"""

import json
import os
import re
import shlex
import subprocess
import sys

PUNCT = set(";&|()")
SEPARATORS = {";", "&", "|", "&&", "||", "(", ")", ";;", "|&", "\n", "!"}
SHELLS = {"sh", "bash", "zsh", "dash", "ksh", "fish"}
KEYWORDS = {"then", "do", "else", "elif", "if", "while", "until", "!", "{", "}", "time"}
# Wrappers that run their arguments as a command. The value is the set of
# options that take an argument, so `sudo -u root nrs` skips `root` too.
WRAPPERS = {
    "sudo": {"-u", "-g", "-h", "-p", "-C", "-D", "-r", "-t", "-U", "-R", "-T", "--user", "--group", "--host", "--prompt", "--login-class", "--chdir", "--role", "--type", "--other-user", "--close-from"},
    "doas": {"-u", "-C"},
    "env": {"-u", "-C", "--unset", "--chdir"},
    "exec": {"-a"},
    "command": set(),
    "builtin": set(),
    "nohup": set(),
    "nice": {"-n", "--adjustment"},
    "ionice": {"-c", "-n", "-p", "--class", "--classdata"},
    "setsid": set(),
    "pkexec": {"--user"},
    "caffeinate": {"-t", "-w"},
    "xargs": {"-I", "-n", "-P", "-L", "-s", "-E", "-d", "-a"},
    "timeout": {"-s", "-k", "--signal", "--kill-after"},
    "gtimeout": {"-s", "-k", "--signal", "--kill-after"},
    "stdbuf": {"-i", "-o", "-e"},
    "arch": set(),
    "chronic": set(),
    "crane-push": set(),
}
DURATION = re.compile(r"^\d+(\.\d+)?[smhd]?$")
ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
DELIM = re.compile(r"^[^\s;&|<>()'\"]+$")
HEREDOC_RX = re.compile(r"(?<!<)<<(?!<)-?\s*(['\"]?)\\?([^\s;&|<>()'\"]+)\1")
SSH_OPTS_WITH_ARG = set("bcDEeFIiJLlmOopQRSWw")
HEREDOC_READERS = SHELLS | {"ssh", "mosh", "sudo", "xargs", "env", "eval", "source", "."}
MAX_DEPTH = 8


# ---------------------------------------------------------------- scanner


def heredoc_delims(line):
    """Delimiters of the heredocs that start on this line.

    Only an unquoted `<<` or `<<-` counts: not `<<<` (a here-string), not a
    `<<` inside quotes, not a shift inside `$(( ))`. When the line does not
    lex (an open quote, as in `git commit -m "$(cat <<'EOF'`), a regex finds
    the opener.
    """
    line = re.sub(r"\$\(\(.*?\)\)", " ", line)  # arithmetic: `<<` is a shift
    if "<<" not in line:
        return []
    lex = shlex.shlex(line, posix=False, punctuation_chars=";&|()")
    lex.whitespace_split = True
    lex.commenters = ""
    try:
        toks = list(lex)
    except ValueError:
        return [m.group(2) for m in HEREDOC_RX.finditer(line)]
    out = []
    for i, t in enumerate(toks):
        if t.startswith(("'", '"')) or not t.startswith("<<") or t.startswith("<<<"):
            continue
        d = t[2:].lstrip("-")
        if not d and i + 1 < len(toks):
            d = toks[i + 1]
        d = d.strip("'\"").lstrip("\\")
        if DELIM.match(d):
            out.append(d)
    return out


def split_heredocs(cmd):
    """Return (text without heredoc bodies, [(opener line, body)])."""
    out, bodies = [], []
    lines = cmd.split("\n")
    i = 0
    while i < len(lines):
        line = lines[i]
        out.append(line)
        i += 1
        for d in heredoc_delims(line):
            body = []
            while i < len(lines) and lines[i].strip() != d:
                body.append(lines[i])
                i += 1
            i += 1
            bodies.append((line, "\n".join(body)))
    return "\n".join(out), bodies


def strip_comments(text):
    """Remove shell comments: an unquoted `#` at the start of a word, to the
    end of its line. `nixpkgs#hello` and `"#1"` are not comments."""
    out = []
    i, n = 0, len(text)
    quote = None
    while i < n:
        c = text[i]
        if quote:
            out.append(c)
            if c == "\\" and quote == '"' and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if c == quote:
                quote = None
            i += 1
            continue
        if c == "\\" and i + 1 < n:
            out.append(text[i : i + 2])
            i += 2
            continue
        if c in "'\"":
            quote = c
            out.append(c)
            i += 1
            continue
        if c == "#" and (i == 0 or text[i - 1] in " \t\n;&|()"):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        out.append(c)
        i += 1
    return "".join(out)


def tokens(text):
    lex = shlex.shlex(text, posix=True, punctuation_chars=";&|()")
    lex.whitespace = " \t\r"  # newlines separate commands
    lex.whitespace_split = True
    lex.commenters = ""
    try:
        raw = list(lex)
    except ValueError:
        # An open quote, or an escaped quote inside $'...': split by hand and
        # keep the separators, so every command position is still checked.
        raw = [t for t in re.split(r"([;&|()\n])|[ \t\r]+", text) if t]
    flat = []
    for t in raw:
        for j, p in enumerate(t.split("\n")):
            if j:
                flat.append("\n")
            if not p:
                continue
            if set(p) <= PUNCT and p not in SEPARATORS:
                # `);` or `)&&`: split into separators.
                flat.extend(re.findall(r"&&|\|\||;;|\|&|[;&|()]", p))
            else:
                flat.append(p)
    return flat


def substitutions(text):
    """Code inside $(...), <(...), >(...) and backticks.

    Text in single quotes is skipped. Inside a substitution, quotes and
    heredoc bodies do not end it early.
    """
    found = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == "'":
            j = text.find("'", i + 1)
            i = n if j < 0 else j + 1
            continue
        if c == "\\":
            i += 2
            continue
        if c == "`":
            j = text.find("`", i + 1)
            if j < 0:
                break
            found.append(text[i + 1 : j])
            i = j + 1
            continue
        if text.startswith("$((", i):
            j = text.find("))", i)
            i = n if j < 0 else j + 2
            continue
        if text.startswith(("$(", "<(", ">("), i):
            end = closing_paren(text, i + 2)
            found.append(text[i + 2 : end])
            i = end + 1
            continue
        i += 1
    return found


def closing_paren(text, start):
    """Index of the `)` that closes a `(` just before start."""
    depth, i, n = 1, start, len(text)
    quote = None
    pending = []
    while i < n:
        c = text[i]
        if quote:
            if c == "\\" and quote == '"':
                i += 2
                continue
            if c == quote:
                quote = None
            i += 1
            continue
        if c == "\n" and pending:
            # Skip heredoc bodies: their parens and quotes are data.
            for d in pending:
                while True:
                    j = text.find("\n", i + 1)
                    line = text[i + 1 : j if j >= 0 else n]
                    i = j if j >= 0 else n
                    if line.strip() == d or i >= n:
                        break
            pending = []
            continue
        if text.startswith("<<", i) and not text.startswith("<<<", i):
            m = HEREDOC_RX.match(text, i)
            if m:
                pending.append(m.group(2))
                i = m.end()
                continue
        if c in "'\"":
            quote = c
        elif c == "\\":
            i += 2
            continue
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return n


def segments(toks):
    """Split tokens into commands. A `|` is kept as a marker word, so a pipe
    into a shell can see the command before it."""
    seg, out = [], []
    for t in toks:
        if t in SEPARATORS:
            if seg:
                out.append(seg)
            seg = ["|"] if t in {"|", "|&"} else []
        else:
            seg.append(t)
    if seg and seg != ["|"]:
        out.append(seg)
    return out


def strip_wrappers(words):
    """Drop leading keywords, assignments, wrappers and wrapper options."""
    while words:
        w = words[0]
        base = os.path.basename(w)
        if w in KEYWORDS or ASSIGN.match(w):
            words = words[1:]
            continue
        if base == "command" and len(words) > 1 and words[1] in {"-v", "-V"}:
            return []  # a lookup, not a run
        if base == "env":
            # env -S 'cmd args': the string is the command line.
            for k, a in enumerate(words[1:], 1):
                if a in {"-S", "--split-string"} and k + 1 < len(words):
                    try:
                        split = shlex.split(words[k + 1])
                    except ValueError:
                        split = words[k + 1].split()
                    words = split + words[k + 2 :]
                    break
                if a.startswith("--split-string="):
                    words = a.split("=", 1)[1].split() + words[k + 1 :]
                    break
            else:
                a = None
            if a is not None and os.path.basename(words[0]) != "env":
                continue
        if base in WRAPPERS:
            argopts = WRAPPERS[base]
            words = words[1:]
            while words and words[0].startswith("-") and words[0] != "-":
                opt = words[0]
                words = words[1:]
                if opt == "--":
                    break
                if opt in argopts and words:
                    words = words[1:]
            if base in {"timeout", "gtimeout"} and words and DURATION.match(words[0]):
                words = words[1:]
            continue
        if base == "flock" and len(words) > 2:
            rest = words[1:]
            while rest and rest[0].startswith("-"):
                rest = rest[1:]
            words = rest[1:]  # the lock file
            continue
        return words
    return words


def after_flag(words, flags):
    """The words after the first of these flags."""
    for k, w in enumerate(words):
        if w in flags:
            rest = words[k + 1 :]
            if rest and rest[0] == "--":
                rest = rest[1:]
            return rest
    return None


def commands(text, depth=0):
    """Yield the word list of every command that the text would run."""
    if depth > MAX_DEPTH or not text:
        return
    text = text.replace("$'", "'")  # ANSI-C quoting: treat as plain quoting
    flat, bodies = split_heredocs(text)
    flat = strip_comments(flat)
    for sub in substitutions(flat):
        yield from commands(sub, depth + 1)
    prev = None
    for words in segments(tokens(flat)):
        piped = words[0] == "|"
        if piped:
            words = words[1:]
        words = strip_wrappers(words)
        if not words:
            prev = None
            continue
        yield words
        yield from inner(words, piped, prev, depth)
        prev = words
    for opener, body in bodies:
        line = re.sub(r"<<-?\s*\S+", " ", opener)
        readers = [strip_wrappers([w for w in s if w != "|"]) for s in segments(tokens(line))]
        if any(r and os.path.basename(r[0]) in HEREDOC_READERS for r in readers):
            yield from commands(body, depth + 1)


def inner(words, piped, prev, depth):
    if not words:
        return
    """The commands that this command runs from its arguments."""
    base = os.path.basename(words[0])
    args = words[1:]
    code = []
    if base in SHELLS:
        for k, w in enumerate(args):
            if re.match(r"^-[A-Za-z]*c[A-Za-z]*$", w):
                rest = args[k + 1 :]
                if rest and rest[0] == "--":
                    rest = rest[1:]
                if rest:
                    code.append(rest[0])
                break
        else:
            here = [w[3:] for w in args if w.startswith("<<<")]
            if "<<<" in args:
                k = args.index("<<<")
                if k + 1 < len(args):
                    here.append(args[k + 1])
            code.extend(here)
            # `echo nrs | sh`: a bare shell reads the output of the command
            # before it.
            if piped and prev and not [a for a in args if not a.startswith("-")]:
                if os.path.basename(prev[0]) in {"echo", "printf"}:
                    code.append(" ".join(a for a in prev[1:] if not a.startswith("-")))
    elif base in {"eval", "watch"}:
        rest = [a for a in args if not a.startswith("-")]
        code.append(" ".join(rest))
    elif base == "su":
        rest = after_flag(args, {"-c", "--command"})
        if rest:
            code.append(rest[0])
    elif base == "nix-shell":
        rest = after_flag(args, {"--run", "--command"})
        if rest:
            code.append(rest[0])
    elif base == "nix" and ("develop" in args or "shell" in args):
        rest = after_flag(args, {"-c", "--command"})
        if rest:
            code.append(shlex.join(rest))
    elif base == "find":
        for k, w in enumerate(args):
            if w in {"-exec", "-execdir", "-ok", "-okdir"}:
                rest = []
                for a in args[k + 1 :]:
                    if a in {";", "+", "\\;"}:
                        break
                    rest.append(a)
                if rest:
                    code.append(shlex.join(rest))
    elif base in {"ssh", "mosh"}:
        rest = list(args)
        while rest and rest[0].startswith("-"):
            opt = rest[0]
            rest = rest[1:]
            val = None
            if len(opt) == 2 and opt[1] in SSH_OPTS_WITH_ARG and rest:
                val, rest = rest[0], rest[1:]
            elif opt.startswith("-o") and len(opt) > 2:
                val = opt[2:]
            # ProxyCommand and LocalCommand run on this machine.
            if opt.startswith("-o") and val:
                m = re.match(r"\s*(proxycommand|localcommand)\s*[=\s]\s*(.*)", val, re.I | re.S)
                if m:
                    code.append(m.group(2))
        if len(rest) > 1:
            code.append(" ".join(rest[1:]))
    elif base == "op" and args[:1] == ["run"]:
        rest = after_flag(args, {"--"})
        if rest:
            code.append(shlex.join(rest))
    elif base == "script":
        rest = [a for a in args if not a.startswith("-")]
        if len(rest) > 1:
            code.append(shlex.join(rest[1:]))
    for c in code:
        yield from commands(c, depth + 1)


# ---------------------------------------------------------------- checks


def host_switch(words):
    w1 = words[0]
    w2 = words[1] if len(words) > 1 else ""
    base = os.path.basename(w1)
    if base in {"nrs", "darwin-rebuild", "nixos-rebuild", "deploy", "deploy-rs", "switch-to-configuration"}:
        return base
    if base == "home-manager" and w2 == "switch":
        return "home-manager switch"
    if base == "nh" and w2 in {"os", "darwin", "home"}:
        return f"nh {w2}"
    if base == "nix" and "run" in words[1:] and any("deploy-rs" in w for w in words[1:]):
        return "nix run deploy-rs"
    if re.search(r"(^|/)scripts/deploy", w1):
        return w1
    return None


GH_WRITES = {
    "pr": {"create", "edit", "comment", "review", "merge"},
    "issue": {"create", "edit", "comment"},
    "release": {"create", "edit"},
    "gist": {"create", "edit"},
    "repo": {"create", "edit"},
}
GIT_WRITES = {"commit", "tag", "notes", "merge", "commit-tree", "revert", "cherry-pick"}


def writes_text(words):
    """The command writes a commit message or GitHub text: (tool, sub) or None."""
    base = os.path.basename(words[0])
    args = words[1:]
    if base == "git":
        for w in args:
            if w in GIT_WRITES:
                return ("git", w)
        return None
    if base == "gh":
        for a, b in zip(args, args[1:]):
            if b in GH_WRITES.get(a, ()):
                return ("gh", a)
        if "api" in args:
            method = after_flag(args, {"-X", "--method"})
            sends = any(a in {"-f", "-F", "--field", "--raw-field", "--input"} or a.startswith(("--field=", "--raw-field=", "--input=")) for a in args)
            if sends and not (method and method[0].upper() == "GET"):
                return ("gh", "api")
    return None


def message_files(words, kind):
    """Files a git or gh command reads its message from."""
    tool, sub = kind
    if tool == "git":
        opts = {"-F", "--file", "-t", "--template"}
    elif sub == "api":
        opts = {"-F", "--field", "--input"}
    else:
        opts = {"-F", "--body-file"}
    out = []
    for k, w in enumerate(words):
        val = None
        if w in opts and k + 1 < len(words):
            val = words[k + 1]
        elif w.startswith("--") and "=" in w and w.split("=", 1)[0] in opts:
            val = w.split("=", 1)[1]
        elif w.startswith("-F") and len(w) > 2 and not w.startswith("--") and "-F" in opts:
            val = w[2:]
        if val is None:
            continue
        if sub == "api" and w not in {"--input"} and not w.startswith("--input="):
            key, eq, v = val.partition("=")
            if not eq or not v.startswith("@"):
                continue
            val = v[1:]
        if val and val != "-":
            out.append(val)
    return out


def read_files(text):
    """Files that the text reads into a message: `cat f`, `< f`, `$(<f)`."""
    out = []
    for m in re.finditer(r"\$\(\s*<\s*([^\s)]+)\s*\)", text):
        out.append(m.group(1))
    for words in commands(text):
        if os.path.basename(words[0]) == "cat":
            out.extend(w for w in words[1:] if not w.startswith("-") and not w.startswith("<<"))
        for k, w in enumerate(words):
            if w == "<" and k + 1 < len(words):
                out.append(words[k + 1])
            elif w.startswith("<") and not w.startswith(("<<", "<(")) and len(w) > 1:
                out.append(w[1:])
    return [f.strip("'\"") for f in out]


ATTRIBUTION = [
    re.compile(
        r"co-authored-by:.*(claude|anthropic|\[bot\]|copilot@users\.noreply\.github\.com|devin-ai|cursoragent@|"
        r"dependabot|renovate|github-actions|noreply@anthropic)",
        re.I,
    ),
    re.compile(r"claude-session(-id)?:\s*\S", re.I),
    re.compile(r"^[\s\"']*session(-id)?:\s*(https?://|session_|[0-9a-f-]{20,})", re.I | re.M),
    re.compile(r"claude\.ai/(code|chat)", re.I),
    re.compile(r"(generated|made|written|created)\s+(with|by)\s+\[?claude", re.I),
    re.compile("\U0001F916"),
]

# Every rule but the bare robot emoji, for fields that hold a name.
NAME_RULES = ATTRIBUTION[:-1]


# Tools that post GitHub text with no shell, so `commands()` never sees them.
# T3 Code gives agents these in place of `gh`. Every word they send is under
# the no-attribution rule, so the scan reads every string in the input and a
# field added later is covered the day it appears.
MCP_TEXT_TOOLS = {
    "mcp__t3-code__comment_on_issue",
    "mcp__t3-code__create_issue",
    "mcp__t3-code__pull_request_create",
    "mcp__t3-code__pull_request_respond",
    "mcp__t3-code__pull_request_review",
    "mcp__t3-code__pull_request_update",
}
MCP_PR_CREATE = "mcp__t3-code__pull_request_create"


# Fields of those tools that hold a name, not prose: a label or a login. Only
# the bare robot emoji is a real label name ("🤖 dependencies"), so those
# fields keep every other rule. A label is still text on the pull request, and
# GitHub makes a label that does not exist yet.
MCP_NAME_KEYS = {"addLabels", "labels", "removeLabels", "requestReviewers"}


# A merge is the GitHub write that cannot be taken back: it puts the change on
# the default branch, and for infra that deploys. CLAUDE.md sets the
# conditions: up to date with the base, CI green, a finished adversarial review
# with no confirmed high finding, `--match-head-commit`, never `--auto`, never
# `--admin`, and a stack only with Jasper. Those conditions live in the autoMode
# rules in settings.json, which a thread in full access never runs, so a merge
# had no gate at all in that mode, on either path.
#
# The `pr-merge` mode gates the one condition that is mechanical and needs no
# network: the commit being merged carries a finished review. CI state and
# whether the branch is up to date with its base need the network and stay
# instruction, and the deny text says so.
#
# What this gate is, and is not. It holds the documented merge commands to
# those conditions. It is not a sandbox, and it cannot be: `git push origin
# HEAD:main`, a raw `curl` to the API, and the browser tools (Executor's
# browserbase, the chrome-devtools plugin, T3's preview_*) all reach a merge
# with no `gh` command for a hook to read. Closing those is a different job
# from this one.
#
# Inside the commands it does read, the rule is an allowlist, because every
# parsing gap in a blocklist is a bypass. In `gh pr merge` only the documented
# form passes: exactly one `--match-head-commit` with a literal 40-character
# hash that a review recorded, no `--auto` and no `--admin`, and no flag that
# gh does not define for that command. Every other merge-shaped `gh` command is
# refused outright, `gh api .../pulls/<n>/merge` and `gh stack merge` included,
# because there the gate cannot pin a commit. Every merge in the command line
# is read, not the first. These five forms each got past the first version of
# this gate, and each has a test below:
#   gh pr merge 1 --match-head-commit <reviewed> && gh pr merge 2
#   gh pr -R o/r merge 5                     (a flag between pr and merge)
#   gh pr merge 1 --match-head-commit <x> --auto=true
#   gh pr merge 1 --match-head-commit <reviewed> --match-head-commit <other>
#   gh api -X PUT repos/o/r/pulls/5/merge
#
# The marker lives in the folder require-adversarial-review.sh writes, under
# <git-common-dir>/adversarial-review/. On a merge the branch is not known, so
# the gate asks whether a file named sha-<40 hex> is there for this head
# commit. Only the name is read. A branch marker records that a review ran on
# that branch, not that it passed, and every marker written before this gate
# holds a commit in its content, so reading content would let a review that
# confirmed a high finding unlock the merge. The skill writes the sha- marker
# only when no confirmed high finding is left, which is what makes the name
# mean "passed".
#
# The gate does not check which repository the pull request is in: a marker
# exists only for a commit reviewed in this checkout, and that same commit
# satisfies the same condition wherever it is merged. It does read the origin
# remote, for one reason: OWN_MERGE_FLOW.
MCP_PR_MERGE = "mcp__t3-code__pull_request_merge"
MARKER_DIR = "adversarial-review"


# gh's own value flags, from its help. A value flag matters because its value
# is not a subcommand word: `gh pr list --search create` opens nothing. The
# merge gate below does not use this list; the create and attribution scans do.
GH_VALUE_FLAGS = {
    "-A", "--author-email", "-b", "--body", "-F", "--body-file",
    "--match-head-commit", "-R", "--repo", "-t", "--subject",
    # Flags of gh's other commands, so their values are never read as a
    # subcommand: `gh pr list --search merge` is no merge.
    "-f", "--field", "--raw-field", "-H", "--header", "-X", "--method",
    "-q", "--jq", "--json", "--template", "-S", "--search", "-L", "--limit",
    "--hostname",
}

# What makes a Bash command a merge, and the only forms this gate allows.
#
# This is an allowlist over the raw command text, not a parser. Two rounds of
# the council broke the parser the same way each time: a flag between `pr` and
# `merge`, a second merge later in the line, a `\` line break, a `GH_REPO=`
# prefix, a pull request URL, a `$( )` where a literal was expected. Each fix
# taught the scanner one more shell feature it had been wrong about, and the
# next round found the next one. So the question is turned around. A command
# that names `gh` and a merge must match one of the forms below whole, or it is
# refused. The forms leave no room for the features that broke the parser, so
# those now fail by construction instead of one fix at a time.
#
# Threat model: this gate covers the honest path. It stops an agent that forgot
# the review, not one that works around the gate. Out of scope, and all of it
# in issue #113: the marker is a plain file that the skill writes with no gate
# of its own, so an agent that writes one unlocks its own merge; quoting that
# splits the word (`mer""ge`); a merge body read from a file; a merge through a
# raw push or API call that never names `gh`; and an alias, since SAFE_HEAD
# below reads shell words and the profile decides what each word runs.
#
# What it refuses that is honest, and the way through each:
#   a loop, a heredoc or a wrapper     run one command per call. A chain or a
#                                      pipe passes when each command in it is
#                                      one of the safe ones (safe_chain)
#   a body or message with `merge`     single quotes, --body-file <file>,
#                                      git commit -F <file>
#   a title with `(` and `merge`       single quotes, drop the scope, or use the MCP
#                                      pull_request_create tool, which this
#                                      gate does not read
#   clustered short flags (-sd)        write them apart
#   a `repository` with no owner       give it as owner/name
#
# Every pattern uses [ \t] and never \s. A bare newline separates commands, so
# \s would let `gh pr merge 5 --squash<newline>--match-head-commit <sha>` match
# as one command, and that merges with nothing pinned.
SP = r"[ \t]+"
NUM = r"[0-9]{1,9}"
# -s squash, -r rebase, -m merge, -d delete-branch, from `gh pr merge --help`.
MERGE_FLAG = r"(?:--squash|--merge|--rebase|--delete-branch|-s|-r|-m|-d)"
# An optional `cd <literal absolute path> &&` prefix, which is how a merge for
# another checkout is written. The path carries no shell metacharacter, so the
# folder whose markers the gate reads is the folder the merge runs in.
CD = r"(?:cd[ \t]+(?P<q>['\"]?)(?P<dir>~?/[^ \t\n'\"$`&|;<>()\\*?\[\]]*)(?P=q)[ \t]*&&[ \t]*)?"

# The one merge form: a pinned head commit, and no flag that changes what is
# merged or where. No -R, no --repo, no URL, no GH_REPO=, no --admin, no
# --auto, no --body. Each of those was a bypass, and each fails this match now.
# --match-head-commit sits outside the repeated groups, so it appears once.
MERGE_PINNED = re.compile(
    rf"[ \t]*{CD}gh{SP}pr{SP}merge(?:{SP}{NUM})?(?:{SP}{MERGE_FLAG})*"
    rf"(?P<mhc>{SP}--match-head-commit(?:{SP}|=)(?P<sha>[0-9a-f]{{40}}))"
    rf"(?:{SP}{MERGE_FLAG})*[ \t]*"
)
# crane's own flow, as settings.json records it: `gh pr merge --squash` on a
# green signoff, with no review marker. The form names no repo of its own, so
# the repo is the one the command runs in, which is what OWN_MERGE_FLOW reads.
MERGE_OWN = re.compile(
    rf"[ \t]*{CD}gh{SP}pr{SP}merge(?:{SP}{NUM})?(?:{SP}(?:--delete-branch|-d))*"
    rf"{SP}(?:--squash|-s)(?:{SP}(?:--delete-branch|-d))*[ \t]*"
)
# The forms of `gh pr merge` that merge nothing: its help, and auto turned off.
MERGE_NOOP = re.compile(
    rf"[ \t]*gh{SP}pr{SP}merge(?:{SP}{NUM})?{SP}(?:--help|-h|--disable-auto)[ \t]*"
)
# A gh command whose own verb cannot merge, and which holds no metacharacter,
# so no second command hides in it. Without this the gate would refuse
# `gh pr view --json mergeable`, which the merge flow itself reads, and every
# comment or issue whose text has the word merge in it.
GH_SAFE_VERB = (
    r"(?:view|list|status|checks|diff|comment|create|edit|close|reopen|ready"
    r"|review|checkout|lock|unlock|pin|unpin|transfer|develop)"
)
# No metacharacter, so no second command hides in the rest of the line. The
# shell here is zsh, where `cat =(cmd)` is process substitution and
# `echo *(e:"cmd":)` is a glob qualifier: both run the command with none of the
# characters a reader expects, so `(`, `)`, `=` and `*` are out with the rest.
# `!` is out too, because a git alias built with it merges later under a name
# this trigger cannot see. The cost is that a conventional-commit subject,
# which carries parentheses, needs single quotes or `-F <file>` when the line
# also names `gh` and a merge. The refusal text says so.
NO_META = r"[^;&|<>$`\\!(){}*=?\n]*"
# The tail is `[ \t]` and not SP: NO_META matches a space itself, so SP plus
# NO_META is two ways to match the same text and the engine tries them all.
# 50,000 spaces took 11.7 s that way, past the hook's 10 s timeout.
GH_SAFE = re.compile(
    rf"[ \t]*gh{SP}(?:"
    rf"(?:pr|issue|release|repo|run|gist|project){SP}{GH_SAFE_VERB}"
    rf"|search{SP}(?:issues|prs|repos|code|commits)"
    rf")(?:[ \t]{NO_META})?"
)
# Commands that cannot merge a pull request at all, so the word merge in their
# text is only text: a commit message, a search term, a file they print. This
# is what lets a commit message name `gh pr merge`, which the commits of this
# very hook do. `git config` is left out on purpose: see NO_META.
# These are shell WORDS, not programs. The Bash tool loads the profile, so an
# alias decides what a head runs: `cat` is an alias for `bat` here, and
# `bat --paging always --pager "<cmd>"` runs the command, proved with a
# stand-in `gh`. So `cat` is out, with `rg` (`--pre <prog>`, run per file) and
# `sort` (`--compress-program <prog>`, run when it spills to disk). An alias
# can still redefine any word left here. That is part of the honest-path model
# in the header, not something a list of words can close.
SAFE_HEAD = re.compile(
    rf"[ \t]*(?:echo|printf|head|tail|grep|jq|wc|uniq|diff|true|false"
    # `rebase`, `fetch`, `pull` and `push` are out: each takes a command as a
    # flag value (`-x`, `--exec`, `--upload-pack`, `--receive-pack`) and runs
    # it. `git rebase -x "touch <file>" --root` was confirmed to run. The verb
    # sits right after `git`, so `git -c <key>=<cmd> <verb>` never matches.
    rf"|git{SP}(?:commit|tag|notes|log|show|diff|status|add|rev-parse|branch"
    rf"|merge|checkout|switch|stash|worktree))"
    rf"(?:[ \t]{NO_META})?"
)

# `gh api` that can only read. With no field, input or header flag, and no
# method or GET, gh sends a GET. So the flags are listed here, and any other
# flag fails the match.
# A `_` can be a single-quoted word (see safe_chain).
API_VALUE = r"[A-Za-z0-9_./,:@\[\]-]+"
API_FLAG = (
    r"(?:--paginate|--slurp|--silent|--include|-i"
    rf"|(?:--method|-X){SP}GET|--method=GET"
    rf"|--cache(?:{SP}|=)[0-9]+[smh]|(?:--jq|-q){SP}(?!-){API_VALUE}|--jq={API_VALUE})"
)
API_READ = re.compile(
    rf"[ \t]*gh{SP}api(?:{SP}{API_FLAG})*{SP}(?!-){API_VALUE}(?:{SP}{API_FLAG})*[ \t]*"
)
# Two heads that a chain of reads needs. Neither runs its argument.
CHAIN_HEAD = re.compile(
    rf"[ \t]*(?:sleep{SP}[0-9.]+[smh]?|cd{SP}(?!-)[A-Za-z0-9_./~-]+)[ \t]*"
)
CHAIN_SEP = re.compile(r"&&|\|\||[;|\n]")
# Two redirects that write no file. Every other `<`, `>` and `&` is refused.
STDERR = re.compile(r"[ \t]2>(?:&1|[ \t]?/dev/null)(?=[ \t;|\n]|$)")
SINGLE_QUOTED = re.compile(r"'([^']*)'")
# The same, as a word of its own. A quote next to other text is part of a word
# that the forms would read wrong.
QUOTED_WORD = re.compile(r"(?:(?<=[ \t\n;|&=])|^)'[^']*'(?=[ \t\n;|&]|$)")
# Two of SAFE_HEAD that safe_chain refuses. `printf` runs code in a quoted
# argument: `printf %d 'path[$(cmd)]'` in zsh, `printf -v 'a[$(cmd)]' x` in
# bash too. `uniq IN OUT` writes a file, and a pipe can feed it. So does
# `git log --output`, with any text from `--format`.
NOT_IN_CHAIN = re.compile(
    rf"[ \t]*(?:printf\b|uniq\b(?!(?:{SP}-[A-Za-z0-9]+)*[ \t]*$)"
    r"|git\b.*[ \t](?:-_|--ou(?!rs)))"
)

# `gh`, and the installed extensions by their own binary name: `gh-stack
# merge` runs the same extension as `gh stack merge`, and its store path is on
# PATH. The names are listed rather than taken as any `gh-<word>`, because that
# read refused ordinary work: `git push -u origin jaspermayone/113-gh-merge-
# gate`, `ls /tmp/gh-merge-notes` and a `gh-pages` branch all hold `gh-` and a
# merge. A new extension that merges would need its name here; `gh extension
# list` is the source. A dot still ends the word, so `github.com` is no gh
# command. Case is ignored because the volume is case-insensitive: `GH`
# resolves to the same binary and `GH --version` prints gh's version.
GH_EXTENSIONS = ("stack", "signoff")
GH_WORD = re.compile(
    r"(?<![A-Za-z0-9_.-])gh(?:-(?:" + "|".join(GH_EXTENSIONS) + r"))?(?![A-Za-z0-9_.-])",
    re.I,
)
# A merge through the API, which names no gh subcommand at all. The paths are
# anchored on `repos/`, so a folder of one's own called `merges` is not a merge.
MERGE_API = re.compile(
    r"pulls/[^ \t'\"]*/merge|repos/[^ \t'\"]*/merges\b"
    r"|mergePullRequest|enablePullRequestAutoMerge",
    re.I,
)
SHA40 = re.compile(r"[0-9a-f]{40}")
# The one repo whose merges run on their own flow: settings.json records that
# `gh pr merge --squash` on a green signoff replaces human review there, so no
# adversarial-review marker exists for it.
OWN_MERGE_FLOW = {"cranebrowser/crane"}


# Only for the wording of a refusal: does the text look like a merge command,
# or did the trigger fire on the word alone? The decision never reads this.
MERGE_SHAPE = re.compile(rf"gh[ \t]+(?:pr|stack)[ \t]+merge|{MERGE_API.pattern}", re.I)


def merge_trigger(text):
    """True when the text could merge a pull request. Read as loosely as it can
    be: `merge` is a plain substring, so `/merges`, `AutoMerge` and
    `mergePullRequest` all fire, and a word boundary cannot miss one."""
    return bool((GH_WORD.search(text) and "merge" in text.lower()) or MERGE_API.search(text))


def safe_chain(text):
    """True when every command of a chain or a pipe is one that cannot merge.

    The text is cut at each separator, also at one inside double quotes. Each
    piece must match a safe form whole, and those hold no metacharacter. So a
    command that the shell starts is always the start of a piece, and its head
    was checked. A cut inside double quotes can only refuse too much.

    The shell does not read what single quotes hold, so that is replaced by a
    `_` first: `--jq '{state, mergeable}'` is an argument, whatever it holds.
    No quoted text ever goes back into the text, because a `;` in it would cut
    one command in two. The cases where a `_` would be wrong:
      `"it's"`          the first real `"` stays in the text whatever the
                        single quotes pair with, so a `"` that is left means
                        that nothing is replaced
      `# it's`          a comment ends at the line break, so a quote pair over
                        a line break is refused
      `'-XPUT'`         a flag, so it becomes `-_`, which is no flag of API_READ
      `''-XPUT`         a flag too, so a quote must be a whole word, or the
                        value after a `=`
      `printf '%d' ..`  see NOT_IN_CHAIN
    """
    if "'" in text:
        content = SINGLE_QUOTED.findall(text)
        if any("\n" in c for c in content):
            return False
        bare = SINGLE_QUOTED.sub(lambda m: "-_" if m[1].startswith("-") else "_", text)
        if "'" in bare:
            return False
        if '"' not in bare:
            if len(QUOTED_WORD.findall(text)) != len(content):
                return False
            text = bare
    pieces = CHAIN_SEP.split(STDERR.sub(" ", text))
    forms = (GH_SAFE, SAFE_HEAD, API_READ, CHAIN_HEAD)
    return all(
        not p.strip() or (any(f.fullmatch(p) for f in forms) and not NOT_IN_CHAIN.match(p))
        for p in pieces
    )


def gh_subcommand(words):
    """The subcommand words of a gh command, with flags and their values out."""
    out, skip = [], False
    for word in words[1:]:
        if skip:
            skip = False
            continue
        if word == "--":
            continue
        if word.startswith("-") and word != "-":
            if word in GH_VALUE_FLAGS:
                skip = True
            continue
        out.append(word)
    return out


def is_pr_create(words):
    if os.path.basename(words[0]) != "gh":
        return False
    return gh_subcommand(words)[:2] == ["pr", "create"]


def git_out(folder, *args):
    """stdout of a git command in `folder`, or None when it cannot run."""
    if not folder:
        return None
    try:
        done = subprocess.run(
            ["git", "-C", folder, *args],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    return done.stdout if done.returncode == 0 else None


def repo_name(value):
    """owner/name from a remote URL, a browser URL or a bare owner/name."""
    if not value or not value.strip():
        return None
    text = value.strip()
    # A github URL names the repo right after the host, and may carry more
    # path after it: .../cranebrowser/crane/pull/5 is still crane.
    found = re.search(r"github\.com[:/]+([^/]+/[^/]+?)(?:\.git)?(?:/|$)", text, re.I)
    if found:
        return found.group(1).lower()
    found = re.fullmatch(r"([^/:]+/[^/:]+?)(?:\.git)?/?", text)
    if found:
        return found.group(1).lower()
    found = re.search(r"[:/]([^/:]+/[^/]+?)(?:\.git)?/?$", text)
    return found.group(1).lower() if found else None


def origin_repo(folder):
    """owner/name of the checkout's origin remote, lowercase, or None."""
    return repo_name(git_out(folder, "remote", "get-url", "origin"))


def reviewed_shas(folder):
    """Commits a finished review recorded here, or None if there is no repo."""
    common = git_out(folder, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if not common or not common.strip():
        return None
    try:
        names = os.listdir(os.path.join(common.strip(), MARKER_DIR))
    except OSError:
        return set()  # no review has ever run in this checkout
    # Only the name counts. A branch marker says a review ran on that branch,
    # not that it passed, and the 57 markers older than this gate hold a commit
    # in their content: reading content would let those unlock a merge.
    return {m.group(1) for m in (re.fullmatch(r"sha-([0-9a-f]{40})", n) for n in names) if m}


def resolve_dir(target, cwd):
    """The checkout a matched merge runs in: its literal `cd` path, else the cwd."""
    return os.path.expanduser(target) if target else cwd


def merge_scope(folder):
    """(refusal, reviewed commits, own flow) for the checkout a merge runs in."""
    if not folder:
        return (
            "the call carries no working directory, so the gate cannot find the review markers. "
            "Run it from the checkout that holds the branch"
        ), None, False
    shas = reviewed_shas(folder)
    if shas is None:
        return (
            f"the working directory ({folder}) is no git checkout, so the gate cannot read the "
            "review markers. Run it from the checkout that holds the branch"
        ), None, False
    # The repo is read for one reason: a repo with its own merge flow asks for
    # no review marker, and crane's form carries no --match-head-commit either,
    # so this has to be settled before the flag is asked for.
    return None, shas, origin_repo(folder) in OWN_MERGE_FLOW


def head_refusal(sha, shas):
    """Why this head commit carries no finished review, or None."""
    if not SHA40.fullmatch(sha):
        return (
            f"the head commit it names ({sha or 'nothing'}) is not a literal 40-character commit "
            "hash. Write the hash itself, never $var or $(git rev-parse HEAD): a hook reads the "
            "command before any shell runs it"
        )
    if sha in shas:
        return None
    return (
        f"no finished adversarial review is recorded for commit {sha}. Run the "
        "adversarial-review skill on that commit, and merge again once it records the sha- "
        "marker. The skill writes that marker only when no confirmed high finding is left, so a "
        "review that found one does not unlock the merge"
    )


AUTO_WHY = (
    "it turns auto-merge on, and CLAUDE.md says to merge with the head commit pinned and never "
    "with auto. Auto-merge would merge a later push that no review has seen. Wait for the checks "
    "yourself, then merge"
)


def bash_merge_refusal(cmd, cwd):
    """Why a shell command that could merge is refused, or None."""
    # The TRIGGER reads the text BOTH ways, raw and with the lines joined.
    # Joining is needed because a `\` at the end of a line is a line join, so
    # the shell reads `mer\<newline>ge` as the word merge. Reading raw as well
    # is needed because joining can destroy a `gh` as easily as it builds a
    # `merge`: `echo ok # a\` and a merge on the next line joins to `# agh pr
    # merge`, where `gh` is no longer a word of its own, and the gate returned
    # before it read a single form.
    #
    # The FORMS are matched against the raw text. A `#` comment ends at the
    # newline whatever precedes it, so a trailing `\` inside a comment is no
    # join at all: `echo ok # x\` and a merge on the next line is two commands
    # to the shell, and joining them made it one `echo` that SAFE_HEAD allowed.
    # No allowed form holds a `\` or a newline, so matching the raw text needs
    # no comment parser. safe_chain cuts at each newline and matches the pieces
    # one by one, so a command after a comment is still read. Only the two ends
    # are stripped, which can hide nothing.
    if not (merge_trigger(cmd) or merge_trigger(cmd.replace("\\\n", ""))):
        return None
    text = cmd.strip()
    if MERGE_NOOP.fullmatch(text) or GH_SAFE.fullmatch(text) or SAFE_HEAD.fullmatch(text):
        return None
    if safe_chain(text):
        return None

    pinned = MERGE_PINNED.fullmatch(text)
    own = None if pinned else MERGE_OWN.fullmatch(text)
    if not (pinned or own):
        if MERGE_SHAPE.search(text):
            why = (
                "it merges, and not in the one form this gate allows: `gh pr merge [number] "
                "--squash --match-head-commit <40-character sha>`, as one command on its own, "
                "with no other flag, no --repo, no pull request URL, no variable and no $( )"
            )
        else:
            # The trigger fired on the word alone. Say so, because the command
            # may never have been a merge and the merge form is no help then.
            why = (
                "the word merge is in its text and the gate cannot prove the command does not "
                "merge, so it refuses rather than guess. Nothing has to be merged for this: put "
                "only commands that read in a chain or a pipe (gh pr view, gh api with no field "
                "or header, git log, grep, jq), or run one command per call; write a body or a "
                "message to a file and pass `--body-file <file>` or `git commit -F <file>`; and "
                "keep & $ ` ( ) * = ? ! out of its text, or in single quotes"
            )
        return why + (
            ". A hook reads the command text before any shell runs it, so a command it cannot "
            "read whole is refused rather than guessed at"
        )

    why, shas, flow = merge_scope(resolve_dir((pinned or own).group("dir"), cwd))
    if why:
        return why
    if flow:
        # The exemption is crane's recorded form, `gh pr merge --squash`, and
        # the pin is allowed with it: CLAUDE.md asks for --match-head-commit on
        # every merge, so refusing the pinned form left the unpinned one as the
        # only way through, which is the weaker command. Taking the pair back
        # out and re-matching keeps --rebase and --merge refused there.
        bare = text if own else (text[: pinned.start("mhc")] + text[pinned.end("mhc") :]).strip()
        if MERGE_OWN.fullmatch(bare):
            return None  # see OWN_MERGE_FLOW
    if own:
        return (
            "it merges with no --match-head-commit. Only crane's own flow allows that, and this "
            "checkout is not crane. Add --match-head-commit <sha> for the reviewed commit"
        )
    return head_refusal(pinned.group("sha"), shas)


def pr_merge_refusal(tool, tool_input, cmd, cwd):
    """Why this merge call is refused, or None."""
    if tool != MCP_PR_MERGE:
        return bash_merge_refusal(cmd, cwd)

    if tool_input.get("auto"):
        return AUTO_WHY
    if tool_input.get("stack"):
        return (
            "it merges a stack. No hook can pin a reviewed commit for each layer, and CLAUDE.md "
            "says to ask first when a pull request is part of a stack. Ask Jasper to run it"
        )
    if tool_input.get("environmentId"):
        return (
            "it merges from another environment, and the hook cannot read that machine's "
            "adversarial-review markers. Merge from that environment, or leave environmentId "
            "out if you meant this machine"
        )
    why, shas, flow = merge_scope(cwd)
    if why:
        return why
    # A repository named in the call can only NARROW the exemption, never grant
    # it. The hook verified the checkout's origin remote; `repository` is a
    # string it cannot check, so replacing the one with the other let a single
    # field merge an unreviewed commit in any repo, from any checkout, as soon
    # as the field said crane.
    named = tool_input.get("repository")
    if isinstance(named, str) and named.strip():
        flow = flow and repo_name(named) in OWN_MERGE_FLOW
    # crane's recorded form is a squash, so the method is read here the way the
    # merge flag is read on the Bash side. The tool's default is a squash.
    method = tool_input.get("method")
    if flow and (not isinstance(method, str) or method.strip().lower() in ("", "squash")):
        return None  # see OWN_MERGE_FLOW
    sha = tool_input.get("expectedHeadSha")
    return head_refusal(sha.strip().lower() if isinstance(sha, str) else "", shas)


# The Executor connector reaches the GitHub API with no shell and no t3-code
# tool, so neither the review gate nor the attribution scan sees the call. An
# agent can open a pull request or post a comment through it. CLAUDE.md answers
# this with "Local tools win: use `gh` for GitHub work", which is instruction,
# not a gate, so the `executor` mode makes it one: no GitHub through Executor.
# Three tools can reach the app, and the gate reads each in its own shape:
#   <server>__github   the app's own tool, {operation, input}
#   <server>__call     {calls: {path, input}}, or a list of them
#   <server>__execute  {code}, a JavaScript program over tools.<app>.<tool>
# Not gated: `search`, `describe` and `skills` read metadata only, and `resume`
# continues a call that already passed this hook, with no way to point it at
# another app. Executor's other apps (phial, linkace, tailscale and the rest)
# are untouched, which is why the matcher names these three tools and not a
# wildcard: the crash handler below fails closed, and a wildcard would take
# every app down with it on a bug in this file.
EXECUTOR_SERVERS = ("claude_ai_Executor", "executor")
EXECUTOR_TOOLS = ("github", "call", "execute")

# An `execute` program reaches the app through the name `github`, however it
# spells it: `tools.github`, `tools?.github`, `tools["github"]`, an alias
# (`const t = tools; t.github`) or a destructure, plain or nested. The scan
# asks only whether that name is in the program at all, read raw. A round 2
# reviewer broke a version that first removed comments and quoted strings: one
# apostrophe inside a template literal, or a `//` inside a URL, swallowed the
# rest of the program and hid the name. Raw text has no such state to get
# wrong. Two things it still misses, by design, because this gates the honest
# path and is not a sandbox: a name built at run time (`tools["git" + "hub"]`),
# and a name that arrives from outside the program. The cost is that any
# github.com URL in a program is refused with it. `call` does the same work
# with no program, and the gate reads only its path.
EXECUTOR_GITHUB_NAME = re.compile(r"\bgithub\b", re.I)
def executor_tool(tool):
    """The Executor tool kind this hook gates (github, call, execute), or None."""
    parts = tool.split("__")
    if len(parts) != 3 or parts[0] != "mcp" or parts[1] not in EXECUTOR_SERVERS:
        return None
    return parts[2] if parts[2] in EXECUTOR_TOOLS else None


def path_is_github(path):
    """True when an Executor call path reaches github, or cannot be read."""
    # Executor's own shape: tools.<app>.<tool>, or <app>.<tool>. Anything else
    # is a shape this gate cannot read, and that is a deny, not an allow.
    found = re.fullmatch(r"(?:tools\.)?([A-Za-z0-9_-]+)(?:\.[A-Za-z0-9_.-]+)?", path.strip())
    return True if not found else found.group(1).lower() == "github"


def executor_github(kind, tool_input):
    """What in this Executor call reaches GitHub, or None."""
    if kind == "github":
        return "the Executor github app"

    if kind == "execute":
        code = tool_input.get("code")
        if not isinstance(code, str):
            return "an execute call whose program the hook cannot read"
        # The reason names no matched text on purpose: quoting it would hand
        # the next attempt the exact string to change.
        if EXECUTOR_GITHUB_NAME.search(code):
            return "the name github in the program"
        return None

    calls = tool_input.get("calls")
    if isinstance(calls, dict):
        calls = [calls]
    if not isinstance(calls, list) or not calls:
        return "a call whose target the hook cannot read"
    for entry in calls:
        if not isinstance(entry, dict):
            return "a call whose target the hook cannot read"
        path = entry.get("path")
        if not isinstance(path, str) or not path.strip():
            return "a call with no readable path"
        if path_is_github(path):
            return f"the path `{path.strip()}`"
    return None


def input_strings(value, out=None, depth=0, names=False):
    """(string, is a name) for every string in a tool input, at any depth."""
    if out is None:
        out = []
    if depth > 20:  # A real tool input is shallow. Deeper is junk, not prose.
        return out
    if isinstance(value, str):
        out.append((value, names))
    elif isinstance(value, dict):
        for k, v in value.items():
            input_strings(v, out, depth + 1, names or k in MCP_NAME_KEYS)
    elif isinstance(value, list):
        for v in value:
            input_strings(v, out, depth + 1, names)
    return out


def first_attribution(text, rules=None):
    """The line that holds the first attribution hit, or None."""
    for rx in ATTRIBUTION if rules is None else rules:
        m = rx.search(text)
        if m:
            line_start = text.rfind("\n", 0, m.start()) + 1
            line_end = text.find("\n", m.end())
            return text[line_start : line_end if line_end >= 0 else None][:200]
    return None


def attribution(cmd, cwd):
    """Return (hit text, unreadable files)."""
    found = False
    files = []
    here = cwd
    for words in commands(cmd):
        if os.path.basename(words[0]) == "cd" and len(words) > 1:
            d = os.path.expanduser(words[1])
            here = d if os.path.isabs(d) else os.path.join(here, d)
            continue
        kind = writes_text(words)
        if kind:
            found = True
            base = here
            if os.path.basename(words[0]) == "git":
                # `git -C dir` changes where git reads a relative -F file.
                k = 1
                while k < len(words) and words[k].startswith("-"):
                    if words[k] == "-C" and k + 1 < len(words):
                        d = os.path.expanduser(words[k + 1])
                        base = d if os.path.isabs(d) else os.path.join(base, d)
                        k += 2
                    elif words[k] in {"-c", "--git-dir", "--work-tree", "--namespace"} and k + 1 < len(words):
                        k += 2
                    else:
                        k += 1
            for f in message_files(words, kind):
                files.append((base, f, True))
    if not found:
        return None, []
    for f in read_files(cmd):
        files.append((here, f, False))
    text = cmd
    unread = []
    for base, f, must in files:
        f = os.path.expanduser(f)
        f = f if os.path.isabs(f) else os.path.join(base, f)
        try:
            with open(f, encoding="utf-8", errors="replace") as fh:
                text += "\n" + fh.read(200000)
        except OSError:
            if must:
                unread.append(f)
    return first_attribution(text), unread


# ---------------------------------------------------------------- main


def deny(reason):
    json.dump(
        {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": reason,
            }
        },
        sys.stdout,
    )


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "host-switch"
    try:
        data = json.load(sys.stdin)
    except ValueError:
        # A hook that prints nothing is an allow, and this is the only
        # mechanical control on these calls. has-pr-create answers with its
        # exit code and the attribution hook on the same matcher denies there.
        if mode == "has-pr-create":
            return 1
        deny(
            "Blocked: the guard hook could not read this tool call, so it could not check it. "
            "Report this, and do not work around the hook."
        )
        return 0
    tool = data.get("tool_name") or ""
    tool_input = data.get("tool_input") or {}
    cmd = tool_input.get("command") or ""
    given_cwd = data.get("cwd") or ""
    # attribution() resolves a message file against the folder, so there a
    # fallback is right. The merge gate must not fall back: the hook's own
    # process directory has nothing to do with the call, and reading markers
    # from it would answer for the wrong checkout.
    cwd = given_cwd or os.getcwd()

    if mode == "has-pr-create":
        if tool == MCP_PR_CREATE:
            return 0
        return 0 if any(is_pr_create(w) for w in commands(cmd)) else 1

    modes = mode.split(",")

    if "pr-merge" in modes and (tool == MCP_PR_MERGE or (not tool.startswith("mcp__") and cmd)):
        why = pr_merge_refusal(tool, tool_input, cmd, given_cwd)
        if why:
            deny(
                f"Blocked: this merge is refused because {why}. The merge conditions in "
                "CLAUDE.md that need the network, CI green and the branch up to date with its "
                "base, are not checked here: check them yourself."
            )
            return 0
        if tool == MCP_PR_MERGE:
            return 0

    kind = executor_tool(tool)
    if kind and "executor" in modes:
        why = executor_github(kind, tool_input)
        if why:
            deny(
                f"Blocked: this call reaches GitHub through Executor ({why}). That path has no "
                "review gate and no attribution scan, so a pull request or a comment would get "
                "past both. Use the `gh` CLI for GitHub work, as CLAUDE.md asks. Executor's "
                "other apps are not affected. A program is refused for the name alone, so when it needed "
                "no GitHub, take the GitHub name out of it, or use `call`, which reads only the path."
            )
        return 0

    # An MCP tool runs no shell: host-switch cannot apply, and the text to
    # check is the input itself.
    if tool in MCP_TEXT_TOOLS:
        if "attribution" in modes:
            # One string at a time: joined, `\s` in a pattern matches across
            # the join, and a title that ends "generated" with a body that
            # starts "with Claude" is denied for text neither field holds.
            hit = next(
                (
                    h
                    for h in (
                        first_attribution(t, NAME_RULES if is_name else None)
                        for t, is_name in input_strings(tool_input)
                    )
                    if h
                ),
                None,
            )
            if hit:
                deny(
                    f"Blocked: the text for `{tool}` has agent attribution ({hit}). Remove "
                    "Co-Authored-By trailers for Claude, Anthropic or bots, session trailers, "
                    'claude.ai links and "Generated with" footers, then call the tool again. '
                    "Assisted-by (nixpkgs only) and Entire-Checkpoint are allowed."
                )
        return 0

    if "host-switch" in modes:
        for words in commands(cmd):
            hit = host_switch(words)
            if hit:
                deny(
                    f"Blocked: `{hit}` switches or deploys a host. Jasper runs these himself. "
                    "Stop and ask him to run the exact command with `!` in the prompt, for example "
                    "`! cd ~/dev/dots && nrs`. Do not run it another way."
                )
                return 0

    if "attribution" in modes:
        hit, unread = attribution(cmd, cwd)
        if hit:
            deny(
                f"Blocked: the message has agent attribution ({hit}). Remove Co-Authored-By "
                "trailers for Claude, Anthropic or bots, session trailers, claude.ai links and "
                '"Generated with" footers, then run the command again. Assisted-by (nixpkgs only) '
                "and Entire-Checkpoint are allowed."
            )
        elif unread:
            deny(
                "Blocked: the hook could not read the message file(s) "
                + ", ".join(unread)
                + " to check them for agent attribution. Pass an absolute path, or put the "
                "message in the command with -m or a heredoc."
            )
        return 0

    return 0


if __name__ == "__main__":
    # A crash here exits non-zero with no decision, which Claude Code treats as
    # a hook that is broken, not as a deny, and the tool runs. Fail closed.
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except BaseException as exc:  # noqa: BLE001 - the guard must never fail open
        # has-pr-create answers with an exit code and writes nothing. 0 means
        # "this call opens a pull request", so the gate in
        # require-adversarial-review.sh still runs. A deny document here would
        # reach Claude Code through that hook's own stdout.
        if len(sys.argv) > 1 and sys.argv[1] == "has-pr-create":
            sys.exit(0)
        deny(
            f"Blocked: the guard hook failed ({type(exc).__name__}: {exc}), so it could not check "
            "this call. Report this, and do not work around the hook."
        )
        sys.exit(0)
