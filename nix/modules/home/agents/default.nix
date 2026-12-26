# One agent setup for every coding agent, not only Claude Code.
#
# Claude Code gets Executor from the claude.ai account's connectors, and its
# rules, hooks and auto mode from ~/.claude (configs.nix). opencode, Crush and
# Codex read none of that, so this module gives them the same things, made from
# the same files:
#
# - Instructions: configs/claude/CLAUDE.md plus a guardrails section made from
#   the autoMode rules in configs/claude/settings.json, at each tool's global
#   AGENTS.md path. Those tools have no auto mode classifier, so the rules it
#   enforces for Claude Code are written out for the model to follow.
# - MCP servers: the list in `servers` below, in each tool's format. Remote
#   servers sign in with OAuth once per tool (see the commands below).
# - Hard denies: the Bash deny rules of settings.json, and the shell-guard and
#   block-mass-kill hooks. opencode 2 gets them as policies (a policy also holds
#   when the session accepts every request) and opencode 1 as permission rules
#   and as a plugin that runs the PreToolUse hooks. Crush and Codex get them as
#   PreToolUse hooks. The .env and *.age read rules that Claude Code asks
#   about are denied in opencode, because autoaccept would accept the ask.
# - Auto mode: opencode 2 TUI sessions accept requests on their own
#   (session.permissions = "autoaccept"), Crush starts in yolo mode (no
#   prompts, dangerous commands refused), and Codex sends approvals to its
#   auto reviewer with the guardrails as its policy. Only Codex's reviewer is
#   a classifier like Claude Code's; in opencode and Crush the denies and
#   Executor's own approvals are the only stops.
#
# Skills are not here: `sk` links ~/.agents/skills into every agent directory.
#
# After nrs, sign in to Executor once per tool:
#   opencode mcp auth executor
#   codex mcp login executor
#   crush: the first session opens the OAuth page.
{
  config,
  lib,
  pkgs,
  isDarwin,
  ...
}:

let
  home = config.home.homeDirectory;

  # ?elicitation_mode=browser makes gated Executor calls pause for approval.
  # With the plain URL, Executor recorded every approval as granted with no
  # prompt (2026-12-07).
  executorUrl = "https://mcp.executor.sh/mcp?elicitation_mode=browser";

  # Remote services go through Executor, not their own MCP server (2026-12-11).
  # Only local servers are listed beside it. REA is not here: rea.nix registers
  # it for every client at its pinned version.
  servers = {
    executor = {
      url = executorUrl;
    };
    qmd = {
      command = "qmd";
      args = [ "mcp" ];
    };
  }
  // lib.optionalAttrs isDarwin {
    proxyman = {
      command = "/Applications/Proxyman.app/Contents/MacOS/mcp-server";
      args = [ ];
    };
  };

  isRemote = s: s ? url;

  claudeSettings = builtins.fromJSON (builtins.readFile ../../../../configs/claude/settings.json);
  rulesOf =
    prefix: list:
    map (r: lib.removeSuffix ")" (lib.removePrefix "${prefix}(" r)) (
      lib.filter (lib.hasPrefix "${prefix}(") list
    );

  # "Bash(nrs *)" becomes "nrs *".
  shellDeny = rulesOf "Bash" (claudeSettings.permissions.deny or [ ]);
  # "Read(~/**/.env)" becomes "*/.env": opencode's * also matches "/".
  secretReads = map (p: "*/" + lib.removePrefix "~/**/" p) (
    rulesOf "Read" (claudeSettings.permissions.ask or [ ])
  );

  autoRules = k: lib.filter (r: r != "$defaults") (claudeSettings.autoMode.${k} or [ ]);
  bullets = rs: lib.concatMapStrings (r: "- ${r}\n") rs;

  guardrails = ''
    ## Guardrails for agents other than Claude Code

    Claude Code enforces these rules with its auto mode classifier. This agent has no such
    classifier, so follow them yourself. They come from `autoMode` in
    `configs/claude/settings.json` in `~/dev/dots`.

    ### Never, even when I say yes

    ${bullets (autoRules "hard_deny")}
    ### Only when I ask for that specific action

    ${bullets (autoRules "soft_deny")}
    ### Allowed without asking

    ${bullets (autoRules "allow")}
    ### Environment

    ${bullets (autoRules "environment")}
    ### Shell commands that are always denied

    ${bullets (map (p: "`${p}`") shellDeny)}
  '';

  instructions = pkgs.writeText "AGENTS.md" (
    builtins.readFile ../../../../configs/claude/CLAUDE.md + "\n---\n\n" + guardrails
  );

  hooksDir = "${home}/.claude/hooks";
  denyPatterns = pkgs.writeText "deny-patterns.json" (builtins.toJSON shellDeny);
  python = "${pkgs.python3}/bin/python3";
  # The same Bash PreToolUse guards as Claude Code. configs.nix installs the
  # two Claude hooks; a missing file lets the call through, as in settings.json.
  preToolUse = [
    {
      command = "${python} ${./deny-patterns.py} ${denyPatterns}";
      timeout = 10;
    }
    {
      command = "test -f ${hooksDir}/shell-guard.py || exit 0; ${python} ${hooksDir}/shell-guard.py host-switch,attribution";
      timeout = 10;
    }
    {
      command = "test -f ${hooksDir}/block-mass-kill.sh || exit 0; bash ${hooksDir}/block-mass-kill.sh";
      timeout = 10;
    }
  ];

  # The Macs run opencode 2 (brew). Linux gets opencode from nixpkgs unstable
  # (shell.nix, luna only), which is still version 1. The config format follows
  # the package, so this branch goes away on its own when nixpkgs has version 2.
  # Then delete opencodeConfigV1.
  opencodeIsV1 = !isDarwin && lib.versionOlder pkgs.unstable.opencode.version "2";

  opencodeServers = lib.mapAttrs (
    _: s:
    if isRemote s then
      {
        type = "remote";
        inherit (s) url;
      }
    else
      {
        type = "local";
        command = [ s.command ] ++ s.args;
      }
  ) servers;

  opencodeConfig = {
    "$schema" = "https://opencode.ai/config.json";
    mcp.servers = opencodeServers;
    # Without autoaccept, shell commands ask.
    permission.bash."*" = "ask";
    # A policy denies after every rule and saved approval, and also holds in
    # an autoaccept session and in `opencode run --auto` (tested 2026-12-21).
    policies =
      map (p: {
        action = "tool.use";
        resource = "shell:${p}";
        effect = "deny";
      }) shellDeny
      ++ map (p: {
        action = "tool.use";
        resource = "read:${p}";
        effect = "deny";
      }) secretReads;
  };

  # opencode 1.18.4 does not start with the version 2 config ("Unrecognized key:
  # policies"), and 1.18.33 starts but drops the policies (both tested
  # 2026-12-23). In version 1 the last rule that matches wins. Nix writes the
  # keys sorted, so "*" comes first and each deny after it wins.
  # read matches the path relative to the project, so a file in its top folder
  # has no "/": the pattern is "*.env", not "*/.env".
  # An approval saved with "Always" wins over these rules, so the shell denies
  # are also in opencodeV1Guard.
  opencodeConfigV1 = {
    "$schema" = "https://opencode.ai/config.json";
    mcp = opencodeServers;
    permission = {
      bash = {
        "*" = "ask";
      }
      // lib.genAttrs shellDeny (_: "deny");
      read = {
        "*" = "allow";
      }
      // lib.genAttrs (map (p: "*" + lib.removePrefix "*/" p) secretReads) (_: "deny");
    };
  };

  opencodeV1Guard = pkgs.writeText "infra-guard.js" (
    builtins.replaceStrings
      [ "const hooks = @hooks@" ]
      [ "const hooks = ${builtins.toJSON preToolUse}" ]
      (builtins.readFile ./opencode-v1-guard.js)
  );

  crushConfig = {
    "$schema" = "https://charm.land/crush.json";
    mcp = lib.mapAttrs (
      _: s:
      if isRemote s then
        {
          type = "http";
          inherit (s) url;
          oauth = true;
        }
      else
        {
          type = "stdio";
          inherit (s) command args;
        }
    ) servers;
    options.default_mode = "yolo";
    hooks.PreToolUse = map (h: {
      matcher = "^bash$";
      inherit (h) command timeout;
    }) preToolUse;
  };

  mergeSpec = pkgs.writeText "agent-merge-spec.json" (
    builtins.toJSON {
      codex_config = "${home}/.codex/config.toml";
      codex_mcp = lib.mapAttrs (_: s: if isRemote s then { inherit (s) url; } else s) servers;
      codex_defaults = {
        approval_policy = "on-request";
        approvals_reviewer = "auto_review";
        sandbox_mode = "workspace-write";
      };
      codex_auto_review_policy = guardrails;
      codex_hooks = "${home}/.codex/hooks.json";
      pre_tool_use = preToolUse;
      marker = "# infra-agents-hook";
      opencode_cli = "${home}/.config/opencode/cli.json";
      opencode_cli_defaults.session.permissions = "autoaccept";
      # Gemini CLI deletes sessions after 30 days by default. Keep them, as
      # cleanupPeriodDays does for Claude Code. Codex, opencode and Crush have
      # no age limit to turn off.
      gemini_settings = "${home}/.gemini/settings.json";
      gemini_forced.general.sessionRetention.enabled = false;
    }
  );
  mergePython = pkgs.python3.withPackages (ps: [ ps.tomlkit ]);

  json = pkgs.formats.json { };
in
{
  # opencode reads opencode.jsonc and the global AGENTS.md from here. force:
  # the old hand file held only "$schema". `opencode mcp add --global` fails
  # on this read-only link: add the server to `servers` above in its place.
  xdg.configFile."opencode/opencode.jsonc" = {
    source = json.generate "opencode.jsonc" (if opencodeIsV1 then opencodeConfigV1 else opencodeConfig);
    force = true;
  };
  xdg.configFile."opencode/plugins/infra-guard.js" = lib.mkIf opencodeIsV1 {
    source = opencodeV1Guard;
  };
  xdg.configFile."opencode/AGENTS.md".source = instructions;

  # Crush reads its user config here. Its own state (models, provider keys)
  # is in ~/.local/share/crush, so nothing writes this file.
  xdg.configFile."crush/crush.json".source = json.generate "crush.json" crushConfig;
  # Crush's default global context file for rules shared with other agents.
  xdg.configFile."AGENTS.md".source = instructions;

  # Codex's global instructions. The hand-written file from before was stale;
  # activation keeps it as AGENTS.md.pre-nix.
  home.file.".codex/AGENTS.md".source = instructions;

  home.activation.backupCodexAgents = lib.hm.dag.entryBefore [ "checkLinkTargets" ] ''
    f="$HOME/.codex/AGENTS.md"
    if [ -f "$f" ] && [ ! -L "$f" ]; then
      $DRY_RUN_CMD mv "$f" "$f.pre-nix"
    fi
  '';

  # Codex's config.toml and hooks.json, opencode's cli.json and Gemini's
  # settings.json are written by the apps (and NotchBar), so they are merged in
  # place, not linked.
  home.activation.mergeAgentConfigs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [[ -v DRY_RUN ]]; then
      ${mergePython}/bin/python3 ${./merge-configs.py} ${mergeSpec} --dry-run || true
    else
      ${mergePython}/bin/python3 ${./merge-configs.py} ${mergeSpec} || echo "agents: merge-configs failed; see above" >&2
    fi
  '';
}
