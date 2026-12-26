#!/usr/bin/env python3
"""PreToolUse hook for Crush and Codex: deny the shell commands that Claude
Code's settings.json denies.

Usage: deny-patterns.py <patterns.json>, with the hook JSON on stdin.

patterns.json is the list of Bash deny patterns from configs/claude/settings.json
("nrs *", "git reset --hard*"), made by nix/modules/home/agents. A pattern
matches the whole command or one part of it between ; & | and newlines, with
the same * wildcard as Claude Code. shell-guard.py is the shell-aware layer
(sh -c, sudo, $(...)); this hook only gives the other agents the same text
rules that Claude Code has.
"""

import fnmatch
import json
import re
import sys


# `git restore . 2>&1` and `FOO=1 nrs` are the same commands as without the
# redirection and the assignment, but the text does not match the pattern.
REDIRECT = re.compile(r"\s*(?:&|\d+)?[<>]{1,2}(?:&\s*[\d-]+|\s*[^\s;&|<>]+)")
ASSIGN = re.compile(r"^(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)+")


def parts(cmd):
    yield cmd.strip()
    for p in re.split(r"[;&|\n]+", REDIRECT.sub("", cmd)):
        p = ASSIGN.sub("", p.strip())
        if p:
            yield p
    for p in re.split(r"[;&|\n]+", cmd):
        p = p.strip()
        if p:
            yield p


def matches(pattern, text):
    # Claude Code: "nrs *" also matches "nrs" with no arguments.
    if fnmatch.fnmatchcase(text, pattern):
        return True
    return pattern.endswith(" *") and text == pattern[:-2]


def main():
    try:
        patterns = json.load(open(sys.argv[1]))
        data = json.load(sys.stdin)
    except (IndexError, OSError, ValueError):
        return 0
    cmd = (data.get("tool_input") or {}).get("command") or ""
    if not isinstance(cmd, str):
        cmd = " ".join(map(str, cmd))
    for text in parts(cmd):
        for pattern in patterns:
            if matches(pattern, text):
                reason = (
                    f"Blocked: `{text}` matches the deny rule `{pattern}`. "
                    "Jasper runs these himself. Stop and ask him to run the exact command."
                )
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
                return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
