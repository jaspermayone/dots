# Centralized application configs
# Manages configs for espanso, btop, gh, etc.
{
  config,
  lib,
  pkgs,
  isDarwin,
  hostname,
  ...
}:

let
  # This repo, checked out on remus. Only used on Darwin: the NixOS hosts do not
  # clone it, so an out-of-store symlink there would dangle, and the activation
  # script below finds no files there and skips.
  infraDir = "/Users/jsp/dev/dots";

  # Jobs and app state that only the dev laptop has.
  isRemus = hostname == "remus";

  # PATH for the background jobs below: they call git, node and the agent CLIs.
  jobPath = lib.concatStringsSep ":" [
    "${config.home.homeDirectory}/.local/share/mise/shims"
    "${config.home.profileDirectory}/bin"
    "/run/current-system/sw/bin"
    "/nix/var/nix/profiles/default/bin"
    "${config.home.homeDirectory}/.local/bin"
    "/opt/homebrew/bin"
    "/usr/local/bin"
    "/usr/bin"
    "/bin"
    "/usr/sbin"
    "/sbin"
  ];

  entireBrain = "${config.home.homeDirectory}/.local/share/entire/plugins/bin/entire-brain";

  # MCP servers of Claude Code on remus. rea has its own module (rea.nix).
  claudeMcpServers = builtins.toJSON {
    clop = {
      command = "/Applications/Clop.app/Contents/Helpers/ClopCLI";
      args = [
        "mcp"
        "serve"
      ];
    };
    proxyman = {
      type = "stdio";
      command = "/Applications/Proxyman.app/Contents/MacOS/mcp-server";
      args = [ ];
    };
    qmd = {
      type = "stdio";
      command = "qmd";
      args = [ "mcp" ];
    };
    traverse = {
      type = "stdio";
      command = "bunx";
      args = [
        "@taciturnaxolotl/traverse@latest"
        "--global"
      ];
    };
  };
in
{
  # btop configuration
  xdg.configFile."btop/btop.conf".source = ../../../configs/btop.conf;

  # Note: gh CLI is configured in nix/modules/home/git.nix via programs.gh

  # Karabiner configuration (keyboard remapping) - macOS only
  xdg.configFile."karabiner/karabiner.json" = lib.mkIf isDarwin {
    source = ../../../configs/karabiner.json;
  };

  # Mise (version manager) configuration
  xdg.configFile."mise/config.toml".source = ../../../configs/mise.toml;

  # Home file configurations (merged together)
  home.file = lib.mkMerge [
    # Claude Code configuration
    {
      ".claude/CLAUDE.md".source = ../../../configs/claude/CLAUDE.md;

      # settings.json is the one Claude Code config the app itself writes: /model,
      # /config and the plugin manager all save to it. A normal home.file source
      # makes it a symlink into the read-only store, so every save fails with
      # EACCES. Point it at the working tree instead, so the app can write and the
      # change lands as a repo diff. Elsewhere keep the store copy.
      ".claude/settings.json".source =
        if isDarwin then
          config.lib.file.mkOutOfStoreSymlink "${infraDir}/configs/claude/settings.json"
        else
          ../../../configs/claude/settings.json;

      # Adversarial review before work lands on the default branch: the skill
      # runs the review, the hook blocks `gh pr create` until it has run.
      ".claude/skills/adversarial-review".source = ../../../configs/claude/skills/adversarial-review;
      ".claude/hooks/require-adversarial-review.sh".source =
        ../../../configs/claude/hooks/require-adversarial-review.sh;

      # Block pkill, killall, kill -1 and other kills by pattern or group. An
      # agent once ran `pkill -f "cat"` and every app on the Mac quit.
      ".claude/hooks/block-mass-kill.sh".source = ../../../configs/claude/hooks/block-mass-kill.sh;

      # Name each session after its work on the first real prompt, so sessions
      # in one repo are not all `<dir>-<2 chars>` in ListAgents and the agent view.
      ".claude/hooks/auto-name-session.sh".source = ../../../configs/claude/hooks/auto-name-session.sh;

      # Shell-aware Bash guard. The deny rules match command text only, so
      # `sh -c 'nrs'` gets past them: this checks every command position for
      # host switches and deploys. It also blocks agent attribution, which the
      # attribution keys in settings.json do not stop when the model writes it,
      # and finds `gh pr create` for require-adversarial-review.sh.
      ".claude/hooks/shell-guard.py".source = ../../../configs/claude/hooks/shell-guard.py;

      # Stop hook: run a repo's scripts/check.sh before Claude finishes, and
      # send the failures back (exit 2). At most 3 tries per session.
      ".claude/hooks/stop-check.sh".source = ../../../configs/claude/hooks/stop-check.sh;

      # The status line that settings.json runs.
      ".claude/statusline-command.sh".source = ../../../configs/claude/statusline-command.sh;

      # First prompt of a session: add the phials that phial-client ranks for it.
      ".claude/hooks/phial-brief.sh".source = ../../../configs/claude/hooks/phial-brief.sh;
    }
    # macOS espanso paths
    (lib.mkIf isDarwin {
      "Library/Application Support/espanso/config/default.yml".source =
        ../../../configs/espanso/config/default.yml;
      "Library/Application Support/espanso/match/base.yml".source =
        ../../../configs/espanso/match/base.yml;
      "Library/Application Support/espanso/match/wit_school.yml".source =
        ../../../configs/espanso/match/wit-school.yml;
      "Library/Application Support/espanso/match/wit-dts.yml".source =
        ../../../configs/espanso/match/wit-dts.yml;
      "Library/Application Support/espanso/match/personal.yml".source =
        ../../../configs/espanso/match/personal.yml;
    })

    # Linux espanso paths
    (lib.mkIf (!isDarwin) {
      ".config/espanso/config/default.yml".source = ../../../configs/espanso/config/default.yml;
      ".config/espanso/match/base.yml".source = ../../../configs/espanso/match/base.yml;
      ".config/espanso/match/wit_school.yml".source = ../../../configs/espanso/match/wit-school.yml;
      ".config/espanso/match/wit-dts.yml".source = ../../../configs/espanso/match/wit-dts.yml;
      ".config/espanso/match/personal.yml".source = ../../../configs/espanso/match/personal.yml;
    })

    # VS Code settings (macOS)
    (lib.mkIf isDarwin {
      "Library/Application Support/Code/User/settings.json".source =
        ../../../configs/vscode/settings.json;
      "Library/Application Support/Code/User/keybindings.json".source =
        ../../../configs/vscode/keybindings.json;
    })

    # VS Code settings (Linux)
    (lib.mkIf (!isDarwin) {
      ".config/Code/User/settings.json".source = ../../../configs/vscode/settings.json;
      ".config/Code/User/keybindings.json".source = ../../../configs/vscode/keybindings.json;
    })
  ];

  # espanso login agent, macOS only. `espanso service register` writes this same
  # plist without KeepAlive, so one crash stops espanso until the next login. On
  # 2026-10-11 the worker crashed while a rebuild relinked the match files, the
  # launcher exited 101, and no trigger worked. Same label as espanso's own file:
  # `espanso start` calls `launchctl start` on it, and `register` never
  # overwrites a plist that already exists.
  launchd.agents.espanso = lib.mkIf isDarwin {
    enable = true;
    config = {
      Label = "com.federicoterzi.espanso";
      # Skip the launcher when espanso already runs. macOS can reopen
      # Espanso.app at login before this agent starts. The launcher then shows
      # the "already running" window and exits 2, KeepAlive counts that as a
      # crash, and the window came back every 10 s (2026-11-08).
      ProgramArguments = [
        "/bin/sh"
        "-c"
        ''
          espanso=/Applications/Espanso.app/Contents/MacOS/espanso
          "$espanso" status >/dev/null 2>&1 && exit 0
          exec "$espanso" launcher
        ''
      ];
      # Shell expansions inherit this PATH (espanso/espanso#233).
      EnvironmentVariables.PATH = lib.concatStringsSep ":" [
        "${config.home.profileDirectory}/bin"
        "/run/current-system/sw/bin"
        "/nix/var/nix/profiles/default/bin"
        "/opt/homebrew/bin"
        "/usr/local/bin"
        "/usr/bin"
        "/bin"
        "/usr/sbin"
        "/sbin"
      ];
      RunAtLoad = true;
      # Restart on a crash, but not after `espanso stop`, which exits 0.
      KeepAlive.SuccessfulExit = false;
      ThrottleInterval = 10;
      StandardErrorPath = "/tmp/espanso.err";
      StandardOutPath = "/tmp/espanso.out";
    };
  };

  # Clear launchd's disabled flag on the espanso agent and load it. On
  # 2026-12-18 the agent was marked disabled in launchd: it was not loaded
  # since the 2026-12-11 boot, espanso ran only as the Espanso.app that
  # loginwindow reopened, and when that process died nothing restarted it.
  # home-manager bootstraps an agent only when its plist changes, and a
  # bootstrap of a disabled agent fails with "5: Input/output error", so the
  # flag stayed. Remove this if espanso must ever be turned off on purpose:
  # this step turns it back on at every activation.
  home.activation.enableEspansoAgent = lib.mkIf isDarwin (
    lib.hm.dag.entryAfter [ "setupLaunchAgents" ] ''
      domain="gui/$(/usr/bin/id -u)"
      label=com.federicoterzi.espanso
      if /bin/launchctl print-disabled "$domain" | /usr/bin/grep -q "\"$label\" => disabled"; then
        run /bin/launchctl enable "$domain/$label"
      fi
      if ! /bin/launchctl print "$domain/$label" >/dev/null 2>&1; then
        run /bin/launchctl bootstrap "$domain" "$HOME/Library/LaunchAgents/$label.plist" || true
      fi
    ''
  );

  # Weekly cleanup of ~/.claude, macOS only. Background tasks make one project
  # folder each, and cleanupPeriodDays removes old sessions but leaves the
  # folders: on 2026-12-02 there were 329, and 111 held nothing. The script
  # removes project folders with no session and no memory, and the
  # projects-audit-*.tar.gz backups of that audit once they are 30 days old.
  launchd.agents.claude-prune-projects = lib.mkIf isDarwin {
    enable = true;
    config = {
      Label = "dev.jaspermayone.claude-prune-projects";
      ProgramArguments = [
        "${pkgs.python3}/bin/python3"
        "-I"
        "${../../../configs/claude/prune-projects.py}"
      ];
      StartCalendarInterval = [
        {
          Weekday = 0;
          Hour = 12;
          Minute = 0;
        }
      ];
      StandardOutPath = "/Users/jsp/Library/Logs/claude-prune-projects.log";
      StandardErrorPath = "/Users/jsp/Library/Logs/claude-prune-projects.log";
    };
  };

  # Keep the qmd index of the Obsidian vault current for the qmd MCP server.
  # Nothing re-indexed it before: on 2026-12-11 the index was 318 days old.
  # `update` re-reads the changed notes, `embed` adds vectors for new chunks only.
  launchd.agents.qmd-update = lib.mkIf isDarwin {
    enable = true;
    config = {
      Label = "dev.jaspermayone.qmd-update";
      ProgramArguments = [
        "/bin/sh"
        "-c"
        "${pkgs.qmd}/bin/qmd update && ${pkgs.qmd}/bin/qmd embed"
      ];
      # Once a day. launchd runs a missed time when the Mac wakes.
      StartCalendarInterval = [
        {
          Hour = 4;
          Minute = 0;
        }
      ];
      ProcessType = "Background";
      LowPriorityIO = true;
      StandardOutPath = "/Users/jsp/Library/Logs/qmd-update.log";
      StandardErrorPath = "/Users/jsp/Library/Logs/qmd-update.log";
    };
  };

  # Upload new Claude Code sessions and memory notes to phial every 5 minutes.
  # Same label and arguments as `phial-client service install` writes, so that
  # command and `service status` see this job. Sign in once by hand:
  # `phial-client login --url https://phial.hogwarts.dev`.
  launchd.agents.phial-client = lib.mkIf isRemus {
    enable = true;
    config = {
      Label = "com.jaspermayone.phial-client";
      ProgramArguments = [
        "${config.home.profileDirectory}/bin/phial-client"
        "sync"
        "--quiet"
      ];
      EnvironmentVariables.PATH = jobPath;
      RunAtLoad = true;
      StartInterval = 300;
      StandardOutPath = "/Users/jsp/Library/Logs/phial-client/sync.log";
      StandardErrorPath = "/Users/jsp/Library/Logs/phial-client/sync.log";
    };
  };

  # Entire's brain plugin keeps the brain of each recorded workspace fresh.
  # --distill runs an agent at most once a day per workspace, so it uses tokens.
  # The label is the one that the plugin's own `setup` installs. The plugin
  # itself is not in Nix: on a new Mac this job does nothing until it is there.
  launchd.agents.entire-brain-watch = lib.mkIf isRemus {
    enable = true;
    config = {
      Label = "io.entire.brain-watch.a2d3fd66";
      ProgramArguments = [
        entireBrain
        "workspace"
        "watch"
        "--distill"
      ];
      EnvironmentVariables = {
        ENTIRE_PLUGIN_DATA_DIR = "/Users/jsp/.local/share/entire/plugins/data/brain";
        PATH = "/Users/jsp/.local/share/entire/plugins/bin:${jobPath}";
      };
      # Runs while the plugin is installed, and starts when it appears.
      KeepAlive.PathState.${entireBrain} = true;
      ThrottleInterval = 60;
      ProcessType = "Background";
      LowPriorityIO = true;
      StandardOutPath = "/Users/jsp/.local/state/entire/logs/watch.log";
      StandardErrorPath = "/Users/jsp/.local/state/entire/logs/watch.log";
    };
  };

  # launchd does not make the folder of a log file.
  home.activation.jobLogFolders = lib.mkIf isRemus (
    lib.hm.dag.entryBetween [ "setupLaunchAgents" ] [ "writeBoundary" ] ''
      run mkdir -p "$HOME/Library/Logs/phial-client" "$HOME/.local/state/entire/logs"
    ''
  );

  # Claude Code writes ~/.claude.json itself, so it cannot be a store link. Set
  # only these servers and keep every other key. A running session can write its
  # own copy back over this one: run mcp-check after a switch.
  home.activation.claudeMcpServers = lib.mkIf isRemus (
    lib.hm.dag.entryAfter [ "writeBoundary" "reaMcpServer" ] ''
      file="$HOME/.claude.json"
      if [ -f "$file" ]; then
        tmp="$(mktemp "$file.XXXXXX")"
        if ${pkgs.jq}/bin/jq --argjson servers ${lib.escapeShellArg claudeMcpServers} \
          '.mcpServers += $servers' "$file" > "$tmp"; then
          if ! cmp -s "$tmp" "$file"; then
            run mv "$tmp" "$file"
          fi
        else
          echo "claude mcp: could not update $file, left it as it was"
        fi
        rm -f "$tmp"
      else
        echo "claude mcp: no $file yet, start Claude Code once, then run nrs"
      fi
    ''
  );

  # qmd's collections. qmd writes this file (`qmd collection add`), so it is
  # copied once on a new Mac and then left alone.
  home.activation.seedQmdIndex = lib.mkIf isRemus (
    lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      if [ ! -e "$HOME/.config/qmd/index.yml" ]; then
        run install -Dm644 ${../../../configs/qmd/index.yml} "$HOME/.config/qmd/index.yml"
      fi
    ''
  );

  # Keep the skills in ~/dev/skills synced to Microsoft 365 Copilot, macOS only.
  # `sk sync` copies the listed skills into the OneDrive Cowork folder and into
  # .build/copilot-plugin. bin/copilot-plugin.sh then publishes that staged plugin
  # with wiqd, shared with only my account, when the skills changed. It needs
  # `mise exec node@24 -- wiqd auth login --interactive`, and it shows a macOS
  # notification when that sign-in expires. node and wiqd come from mise, so the
  # agent runs under `mise exec`.
  # The same run also publishes the claude.ai build: bin/claude-ai-publish.sh pushes
  # .build/claude-ai to jaspermayone/skills-marketplace, which claude.ai reads as a
  # plugin marketplace. It needs 1Password unlocked for the git push over SSH.
  launchd.agents.copilot-skills = lib.mkIf isDarwin {
    enable = true;
    config = {
      Label = "dev.jaspermayone.copilot-skills";
      ProgramArguments = [
        "/bin/sh"
        "-c"
        ''
          cd /Users/jsp/dev/skills || exit 1
          date
          mise exec -- node bin/sk.mjs sync
          mise exec -- bin/copilot-plugin.sh
          mise exec -- bin/claude-ai-publish.sh
        ''
      ];
      EnvironmentVariables.PATH = lib.concatStringsSep ":" [
        "${config.home.profileDirectory}/bin"
        "/run/current-system/sw/bin"
        "/nix/var/nix/profiles/default/bin"
        "/usr/bin"
        "/bin"
      ];
      RunAtLoad = true;
      StartInterval = 3600;
      StandardOutPath = "/Users/jsp/Library/Logs/copilot-skills.log";
      StandardErrorPath = "/Users/jsp/Library/Logs/copilot-skills.log";
    };
  };

  # Activation script to decrypt secrets for user configs. The espanso secret
  # matches are not here: on remus they are an agenix secret in
  # nix/hosts/remus/default.nix.
  # This reads from infraDir. It read from the archived `dots` checkout until
  # 2026-10-29, which no longer existed on remus, so every activation silently
  # skipped npmrc, bunfig.toml and the Claude GitHub token.
  # This runs on every home-manager activation
  home.activation.decryptUserSecrets = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    SECRETS_DIR="${infraDir}/secrets"
    CONFIGS_DIR="${infraDir}/configs"
    AGE="${pkgs.age}/bin/age"
    # The classic age key that opens these secrets. remus has a remus-only age
    # key (remus-classic in secrets/secrets.nix); the other hosts use their
    # user SSH key.
    SSH_KEY="$HOME/.config/age/identity.classic"
    [ -f "$SSH_KEY" ] || SSH_KEY="$HOME/.ssh/id_ed25519"

    # Write base configs (non-secret portions, always applied)
    # Secrets are appended below inside the SSH key check
    [ -f "$CONFIGS_DIR/npmrc" ]      && $DRY_RUN_CMD cp "$CONFIGS_DIR/npmrc"      "$HOME/.npmrc"      || echo "configs: skipping npmrc (not in local clone)"
    [ -f "$CONFIGS_DIR/bunfig.toml" ] && $DRY_RUN_CMD cp "$CONFIGS_DIR/bunfig.toml" "$HOME/.bunfig.toml" || echo "configs: skipping bunfig.toml (not in local clone)"
    # pnpm global settings (the release-age gate). A copy, not a store link: pnpm writes to
    # this file (`pnpm config set --global`, build approvals).
    if [ -f "$CONFIGS_DIR/pnpm-config.yaml" ]; then
      $DRY_RUN_CMD mkdir -p "$HOME/Library/Preferences/pnpm"
      $DRY_RUN_CMD cp "$CONFIGS_DIR/pnpm-config.yaml" "$HOME/Library/Preferences/pnpm/config.yaml"
    else
      echo "configs: skipping pnpm-config.yaml (not in local clone)"
    fi

    # Bundler: record SHA256 checksums in lockfiles and verify them on install
    # (supply-chain protection). Locked versions are never updated implicitly.
    # Global frozen is not used: it blocks first installs and `bundle add`.
    # Merges with existing ~/.bundle/config; does not overwrite auth tokens etc.
    if command -v bundle &>/dev/null; then
      bundle config unset --global frozen 2>/dev/null || true
      bundle config set --global lockfile_checksums true 2>/dev/null || true
    fi

    # Only proceed if we have a key for decryption
    if [ -f "$SSH_KEY" ]; then
      # Append npmrc auth tokens (registry credentials)
      NPMRC_SECRET="$SECRETS_DIR/npmrc.age"
      if [ -f "$NPMRC_SECRET" ]; then
        printf '\n' >> "$HOME/.npmrc"
        $AGE -d -i "$SSH_KEY" "$NPMRC_SECRET" >> "$HOME/.npmrc" 2>/dev/null || echo "Warning: Failed to decrypt npmrc"
      fi

      # The Claude GitHub token is no longer decrypted here. .zshrc exported
      # it to every process for the github plugin's MCP server, which is
      # disabled: GitHub goes through gh and Executor (2026-12-20). Remove
      # the leftover plaintext copy.
      $DRY_RUN_CMD rm -f "$HOME/.config/claude/github-token"
    else
      echo "Warning: no age key ($HOME/.config/age/identity.classic or $HOME/.ssh/id_ed25519): npmrc tokens were not decrypted" >&2
    fi
  '';
}
