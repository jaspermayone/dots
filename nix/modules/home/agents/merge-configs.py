#!/usr/bin/env python3
"""Merge the managed agent settings into the config files that the apps
themselves write: ~/.codex/config.toml, ~/.codex/hooks.json, opencode's
cli.json and ~/.gemini/settings.json. A store link would break the app's own
saves, so this edits the files in place and keeps everything else in them,
their mode included (Gemini's is 0600).

Usage: merge-configs.py <spec.json> [--dry-run]

The spec comes from nix/modules/home/agents/default.nix:
- codex_config, codex_mcp: add each MCP server table that is missing. A
  server that is already there is not changed.
- codex_defaults: set each top-level key that is missing.
- codex_auto_review_policy: always written, so the guardrails stay in step.
- codex_hooks, pre_tool_use, marker: hook entries whose command carries the
  marker are replaced on every run; other entries (NotchBar, impeccable) stay.
- opencode_cli, opencode_cli_defaults: set each nested key that is missing.
- gemini_settings, gemini_forced: always written, so the history setting stays
  in step. Skipped on a host without ~/.gemini.
"""

import json
import os
import sys

import tomlkit


def write_if_changed(path, old, new, dry):
    if old == new:
        return
    if dry:
        print(f"would update {path}")
        return
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    # Set the mode before the content: these files can hold tokens.
    mode = os.stat(path).st_mode & 0o777 if os.path.exists(path) else 0o600
    if os.path.exists(tmp):
        os.remove(tmp)
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
        os.fchmod(f.fileno(), mode)
        f.write(new)
    os.replace(tmp, path)
    print(f"updated {path}")


def read(path):
    try:
        with open(path) as f:
            return f.read()
    except FileNotFoundError:
        return ""


def codex_config(spec, dry):
    path = spec["codex_config"]
    old = read(path)
    doc = tomlkit.parse(old)
    for key, value in spec["codex_defaults"].items():
        if key not in doc:
            doc[key] = value
    servers = doc.get("mcp_servers")
    if servers is None:
        servers = tomlkit.table(is_super_table=True)
        doc["mcp_servers"] = servers
    for name, server in spec["codex_mcp"].items():
        if name not in servers:
            t = tomlkit.table()
            for k, v in server.items():
                t[k] = v
            servers[name] = t
    review = doc.get("auto_review")
    if review is None:
        review = tomlkit.table()
        doc["auto_review"] = review
    review["policy"] = tomlkit.string(spec["codex_auto_review_policy"], multiline=True)
    write_if_changed(path, old, tomlkit.dumps(doc), dry)


def codex_hooks(spec, dry):
    path = spec["codex_hooks"]
    old = read(path)
    data = json.loads(old) if old.strip() else {}
    marker = spec["marker"]
    pre = data.setdefault("hooks", {}).setdefault("PreToolUse", [])
    kept = []
    for group in pre:
        group = dict(group)
        group["hooks"] = [h for h in group.get("hooks", []) if marker not in h.get("command", "")]
        if group["hooks"]:
            kept.append(group)
    kept.append(
        {
            "matcher": "Bash",
            "hooks": [
                {"type": "command", "command": f"{h['command']} {marker}", "timeout": h["timeout"]}
                for h in spec["pre_tool_use"]
            ],
        }
    )
    data["hooks"]["PreToolUse"] = kept
    write_if_changed(path, old, json.dumps(data, indent=2) + "\n", dry)


def set_missing(target, defaults):
    for key, value in defaults.items():
        if isinstance(value, dict):
            set_missing(target.setdefault(key, {}), value)
        else:
            target.setdefault(key, value)


def opencode_cli(spec, dry):
    path = spec["opencode_cli"]
    old = read(path)
    data = json.loads(old) if old.strip() else {"$schema": "https://opencode.ai/v2/cli.json"}
    set_missing(data, spec["opencode_cli_defaults"])
    write_if_changed(path, old, json.dumps(data, indent=2) + "\n", dry)


def set_forced(target, values):
    for key, value in values.items():
        if isinstance(value, dict):
            if not isinstance(target.get(key), dict):
                target[key] = {}
            set_forced(target[key], value)
        else:
            target[key] = value


def gemini_settings(spec, dry):
    path = spec["gemini_settings"]
    if not os.path.isdir(os.path.dirname(path)):
        return
    old = read(path)
    data = json.loads(old) if old.strip() else {}
    set_forced(data, spec["gemini_forced"])
    write_if_changed(path, old, json.dumps(data, indent=2) + "\n", dry)


def main():
    spec = json.load(open(sys.argv[1]))
    dry = "--dry-run" in sys.argv[2:]
    status = 0
    for step in (codex_config, codex_hooks, opencode_cli, gemini_settings):
        try:
            step(spec, dry)
        except Exception as e:  # one broken file must not stop the others
            print(f"merge-configs: {step.__name__}: {e}", file=sys.stderr)
            status = 1
    return status


if __name__ == "__main__":
    sys.exit(main())
