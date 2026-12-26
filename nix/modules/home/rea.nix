# REA (rea-agents): reverse engineering for agents, https://github.com/morluto/rea
#
# One version pins both halves: the MCP server that Claude Code and Claude
# Desktop start, and the skill that describes that server's tools.
# `npx rea-agents setup` did both by hand before, and a skill from a newer
# version names tools the pinned server does not have. To update: change version and hash (nix store prefetch-file
# on the npm tarball), then nrs.
#
# Ghidra is REA's deep-analysis provider: the 12.1.x release with native tools built
# for Apple silicon (nix/packages/ghidra-release). It runs headless, so a sleeping
# display or a locked screen does not stop it. Hopper, the other provider, is a GUI
# app and is installed by hand in ~/Applications on remus (the hopper-disassembler
# cask installs a demo build in /Applications).
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}:

let
  version = "6.8.0";

  # How long REA waits for Hopper to load a target. REA waits 120 s by default,
  # and a 100+ MB browser binary needs much longer: ask-agent took 15.5 minutes,
  # and ask-browser was still loading after 45 (2026-12-03).
  hopperStartupMs = 2700000;

  # How long REA waits for Ghidra's import and full auto-analysis, with every
  # analyzer on. Ghidra was still in its decompiler-based analyzers 20 minutes into
  # ask-browser (146 MB), and a full analysis of a binary that size takes hours.
  # REA runs Ghidra with -readOnly -deleteProject, so the analysis is gone when the
  # session closes: a REA snapshot replays only the answers already asked. Ask
  # every question for a binary in the session that analysed it, and write the
  # answers down. 4 h is also the ceiling for a runtime raise of
  # ghidra.startup_timeout_ms: above it, Claude Code stops the call first.
  ghidraStartupMs = 4 * 3600000;

  # A decompile has no time limit by default. Bound it, so one slow decompile at
  # the end of the analysis cannot push the call past Claude Code's limit, which
  # would close Ghidra and lose the analysis. The bound is per function:
  # decompile_all and batch_decompile can still pass the limit, so run them on
  # small, filtered sets of functions.
  ghidraDecompileSeconds = 600;

  ghidra = pkgs.callPackage ../../packages/ghidra-release { };

  tarball = pkgs.fetchurl {
    url = "https://registry.npmjs.org/rea-agents/-/rea-agents-${version}.tgz";
    hash = "sha256-jVQux2qcs1BYS2CmycCIcG/4EtW7WwlMIMlbbcJWmLs=";
  };

  skill = pkgs.runCommand "rea-skill-${version}" { } ''
    tar -xzf ${tarball} package/skills/reverse-engineer-anything
    cp -r package/skills/reverse-engineer-anything $out
  '';

  # The entry that `rea-agents setup` writes to ~/.claude.json, at this version.
  server = builtins.toJSON {
    command = "npx";
    args = [
      "-y"
      "rea-agents@${version}"
      "mcp"
    ];
    # Claude Code stops a silent MCP call after about 30 minutes, before REA's own
    # Hopper wait ends, and the session then needs a REA restart (2026-12-03). This
    # per-server limit (ms) replaces that. It is a hard wall clock for every rea
    # call, also one that sends progress, so any call longer than it stops too.
    # It stays 15 minutes above the longer provider wait (Ghidra's with one
    # decompile), so REA reports its own timeout first. It applies to every rea
    # call, so one hung call can hold a session for 4 h 25 min.
    # Claude Code only: rea_set removes it for the other clients.
    timeout = lib.max hopperStartupMs (ghidraStartupMs + ghidraDecompileSeconds * 1000) + 900000;
    env = {
      # Hopper is installed by hand in ~/Applications (not the cask).
      HOPPER_LAUNCHER_PATH = "${config.home.homeDirectory}/Applications/Hopper Disassembler.app/Contents/MacOS/hopper";
      REA_HOPPER_STARTUP_TIMEOUT_MS = toString hopperStartupMs;
      GHIDRA_INSTALL_DIR = "${ghidra}";
      # Ghidra 12.1 needs JDK 21.
      JAVA_HOME = pkgs.jdk21.home;
      REA_GHIDRA_STARTUP_TIMEOUT_MS = toString ghidraStartupMs;
      REA_GHIDRA_DECOMPILE_TIMEOUT_SECONDS = toString ghidraDecompileSeconds;
      # Ghidra's Objective-C Message analyzer hung on browser binaries (Yab, Vane,
      # Bay, Airc) and timed out on Facet: one decompiler thread spun on one
      # function for hours. With it left out, Yab finished in 38 min (2026-12-07).
      # Every Ghidra read then records this preset in its analysis profile, and a
      # snapshot made with it does not match a profile without it. Ghidra then
      # resolves no objc_msgSend call targets, so selector callers and xrefs in a
      # Mach-O read are incomplete. REA stops the import if the name is not an
      # analyzer in the pinned Ghidra: check it when you bump ghidra-release.
      REA_GHIDRA_DISABLED_ANALYZERS = "Objective-C Message Analyzer";
      # REA starts Ghidra's JVM with a 2 GB heap by default, too small to analyse
      # a 100+ MB browser binary. remus has 64 GB; the native decompiler processes
      # need memory beside the heap.
      GHIDRA_HEADLESS_MAXMEM = "16G";
    };
  };
in
lib.mkIf isDarwin {
  # Claude Code only. ~/.agents/skills is the hub that sk (~/dev/skills) manages.
  home.file.".claude/skills/reverse-engineer-anything".source = skill;

  # Each client below keeps its MCP servers under .mcpServers in a JSON file that
  # the app writes itself, so the file cannot be a store link. Set only
  # mcpServers.rea in each and keep every other key. Write a temp file, then move
  # it, so a failed jq leaves the file as it was. Add a client with one line.
  # Claude Desktop and Claude Code both rewrite their file from memory while
  # they run, so an open app or session can drop the entry or lose a write made
  # during nrs. Quit Claude Desktop before nrs, and run mcp-check after it.
  home.activation.reaMcpServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    rea_set() {
      file="$1"
      filter="$2"
      if [ ! -f "$file" ]; then
        echo "rea: no $file yet, start the app once, then run nrs"
        return 0
      fi
      tmp="$(mktemp "$file.XXXXXX")"
      if ${pkgs.jq}/bin/jq --argjson rea ${lib.escapeShellArg server} \
        "$filter" "$file" > "$tmp"; then
        $DRY_RUN_CMD mv "$tmp" "$file"
        rm -f "$tmp" # left over only in a dry run
      else
        rm -f "$tmp"
        echo "rea: could not update $file, left it as it was"
      fi
    }
    rea_set "$HOME/.claude.json" '.mcpServers.rea = $rea'
    # Claude Desktop's server schema has no timeout key.
    rea_set "$HOME/Library/Application Support/Claude/claude_desktop_config.json" \
      '.mcpServers.rea = ($rea | del(.timeout))'
  '';
}
