#!/usr/bin/env bash
# Fast local checks. The Claude Code Stop hook runs this file when the tree changed.
# It does not run `nix flake check`: that needs the remote linux builder. Run it before a push.
set -euo pipefail
cd "$(dirname "$0")/.."
nix fmt -- --ci
bash configs/claude/hooks/test-hooks.sh
