# Dippet - Mac Mini: the always-on AI agent box.
#
# Since the 2026-12-14 reset, dippet runs Claude Code as a Remote Control
# server in ~/work. Jasper starts and talks to sessions from the Claude mobile
# app or claude.ai/code when he is away from remus. The agent works on this
# machine: its own folder, a real (not headless) Google Chrome through Claude
# in Chrome, and GUI apps such as Discord through the Claude desktop app's
# computer use. The services that ran here before the reset (Ollama, the MCP
# proxies, crane app checks, forks-sync, Spindle, Postgres apps, Hermes) are
# gone. Their data is on remus in ~/Backups/dippet-2026-12-14.
{
  config,
  pkgs,
  lib,
  inputs,
  hostname,
  ...
}:

let
  agentHome = "/Users/jsp";
  workDir = "${agentHome}/work";

  # Starts the Remote Control server. Claude Code comes from the official
  # native installer, not from Nix: it updates itself in the background, and
  # the 04:00 switch below upgrades no Homebrew packages. The install runs
  # here and not in an activation script, because activation must do no
  # network I/O (an activation git pull once bricked alastor).
  claudeRemoteControl = pkgs.writeShellScript "claude-remote-control" ''
    set -euo pipefail
    mkdir -p ${workDir}
    if [ ! -x ${agentHome}/.local/bin/claude ]; then
      # Download first and run only a complete file: a pipe into bash runs a
      # cut-off script when curl fails part way.
      installer=$(/usr/bin/mktemp)
      /usr/bin/curl -fsSL -o "$installer" https://claude.ai/install.sh
      /bin/bash "$installer"
      /bin/rm -f "$installer"
    fi
    cd ${workDir}
    exec ${agentHome}/.local/bin/claude remote-control \
      --name dippet \
      --permission-mode auto \
      --chrome
  '';

  # The Obsidian vault on dippet. The Obsidian app keeps it in step with the
  # other devices through LiveSync (CouchDB on riddle). Set up by hand once,
  # see docs/dippet.md.
  vaultDir = "${agentHome}/Obsidian/Jasper";

  vaultMcpPort = 8766;

  # qmd serves MCP over Streamable HTTP itself (`qmd mcp --http`, qmd 2.x).
  # alastor checks the bearer key in front of it (see
  # nix/modules/services/supergateway-proxy).
  #
  # One long-lived process serves every client and keeps the three models
  # loaded. Until 2026-12-18, supergateway --stateful started one qmd for each
  # session: an idle session held its own copy of the models, and a `query`
  # next to it ran dippet out of GPU memory (Metal OOM, SIGABRT).
  #
  # It listens only on dippet's tailnet address, so it is not open on the LAN
  # that dippet sits on. The address is read from the interfaces at each start,
  # not written here, so a new address after a re-login needs no edit, only a
  # restart: `launchctl kickstart -k gui/$(id -u)/org.nixos.vault-mcp`. Until
  # Tailscale is up there is none, the script exits, and launchd tries again.
  #
  # qmd refuses a Host header that is not its bind address. Traefik on alastor
  # passes the public name, so QMD_ALLOWED_HOSTS lists it, and the tailnet name
  # for checks from the tailnet. The health check is GET /health.
  vaultMcp = pkgs.writeShellScript "vault-mcp" ''
    set -euo pipefail
    # Tailscale's addresses are in 100.64.0.0/10 (100.64 to 100.127).
    # awk reads to the end: an early exit would stop ifconfig with SIGPIPE,
    # and pipefail would then end the script.
    addr=$(/sbin/ifconfig | /usr/bin/awk '$1 == "inet" && $2 ~ /^100\./ { split($2, o, "."); if (!f && o[2] >= 64 && o[2] <= 127) { print $2; f = 1 } }')
    if [ -z "$addr" ]; then
      echo "vault-mcp: no tailnet address yet" >&2
      exit 1
    fi
    export QMD_ALLOWED_HOSTS="obsidian.hogwarts.dev,dippet,dippet.wildebeest-stargazer.ts.net"
    exec ${lib.getExe pkgs.qmd} mcp --http \
      --host "$addr" \
      --port ${toString vaultMcpPort}
  '';

  # mirror (jaspermayone/mirror), the voice service behind extension 7000 on
  # the desk phone. Asterisk on howler opens one websocket per call to
  # ws://dippet:8790/call; mirror runs speech-to-text, Claude and
  # text-to-speech on this machine. Like vault-mcp, it listens only on the
  # tailnet address, read at each start. The tailnet ACL lets howler
  # (tag:phone) and Jasper's own untagged devices (the autogroup:member grant)
  # reach the port, not alastor. mirror itself accepts calls only from
  # howler's tailnet address (MIRROR_ALLOWED_PEERS), then asks for the PIN.
  # howler's address changes only if howler joins the tailnet again: then
  # update it here (`tailscale ip -4` on howler).
  #
  # Set up once by hand (docs/dippet.md): clone jaspermayone/mirror to
  # ~/dev/mirror. Update it by hand too: git pull, then
  # `launchctl kickstart -k gui/$(id -u)/org.nixos.mirror`. The first start
  # downloads Python, the packages and the speech models.
  mirrorDir = "${agentHome}/dev/mirror";
  howlerTailnetAddress = "100.99.192.0";
  mirror = pkgs.writeShellScript "mirror" ''
    set -euo pipefail
    addr=$(/sbin/ifconfig | /usr/bin/awk '$1 == "inet" && $2 ~ /^100\./ { split($2, o, "."); if (!f && o[2] >= 64 && o[2] <= 127) { print $2; f = 1 } }')
    if [ -z "$addr" ]; then
      echo "mirror: no tailnet address yet" >&2
      exit 1
    fi
    if [ ! -d ${mirrorDir}/.git ]; then
      echo "mirror: clone jaspermayone/mirror to ${mirrorDir} first (docs/dippet.md)" >&2
      exit 1
    fi
    set -a
    . ${config.age.secrets.mirror-env.path}
    set +a
    export MIRROR_HOST="$addr"
    export MIRROR_ALLOWED_PEERS="${howlerTailnetAddress}"
    cd ${mirrorDir}
    exec ${lib.getExe pkgs.uv} run --frozen python -m mirror
  '';
in
{
  imports = [ ../../modules/system/age-identity ];

  # dippet runs unattended git jobs (the self-update fetch, and the agent's own
  # git work). They run when nobody is at the machine and the 1Password agent
  # can be locked, so GitHub stays on HTTPS with the gh token. See
  # jsp.git.githubTransport in nix/modules/home/git.nix.
  home-manager.users.jsp.jsp.git.githubTransport = "https";

  # Disable nix-darwin's Nix management (using Determinate Nix installer)
  nix.enable = false;

  # nix/darwin/default.nix turns these on for remus. Both need nix.enable, so
  # they fail the assertions here. Determinate Nix owns the daemon instead.
  nix.linux-builder.enable = lib.mkForce false;
  nix.gc.automatic = lib.mkForce false;

  # The 04:00 switch below has no terminal, so a cask upgrade that asks for a
  # sudo password fails and aborts activation. Only install missing entries
  # here; upgrade Homebrew packages by hand with `brew upgrade`.
  homebrew.onActivation.upgrade = lib.mkForce false;

  # Auto-update from GitHub daily at 4am.
  # jaspermayone/dots is private and root's Nix has no GitHub token, so a
  # github: flake ref 404s. jsp's clone fetches through the gh credential
  # helper instead. git archive exports the committed origin/main only, so
  # uncommitted edits in the clone never reach the switch.
  #
  # This daemon runs as root and builds what jsp's clone holds. The agent below
  # runs as jsp and can change that clone, its git config and the push to
  # main, so on dippet the agent can reach root through this switch. That is
  # accepted for now (2026-12-14); see docs/dippet.md, Security.
  launchd.daemons.nix-darwin-upgrade = {
    script = ''
      set -euo pipefail
      repo=/Users/jsp/dev/dots
      src=/private/var/lib/nix-darwin-upgrade/src

      /usr/bin/sudo -u jsp -H ${pkgs.git}/bin/git -C "$repo" fetch origin main
      rm -rf "$src"
      mkdir -p "$src"
      /usr/bin/sudo -u jsp -H ${pkgs.git}/bin/git -C "$repo" archive origin/main \
        | /usr/bin/tar -x -C "$src"

      echo "Switching to origin/main at $(/usr/bin/sudo -u jsp -H ${pkgs.git}/bin/git -C "$repo" rev-parse --short origin/main): $(date)"
      /run/current-system/sw/bin/darwin-rebuild switch --flake "path:$src#dippet"
    '';
    serviceConfig = {
      StartCalendarInterval = [
        {
          Hour = 4;
          Minute = 0;
        }
      ];
      StandardOutPath = "/var/log/nix-darwin-upgrade.log";
      StandardErrorPath = "/var/log/nix-darwin-upgrade.log";
    };
  };

  # Claude Code Remote Control server.
  #
  # A user agent, not a daemon: only a process in the logged-in desktop session
  # can drive Chrome and other GUI apps. One server takes many sessions; each
  # session started from the app works in ~/work.
  #
  # Set by hand once (Nix cannot), see docs/dippet.md: log in with `claude`,
  # install and sign in to the Claude in Chrome extension, and grant the
  # Claude desktop app Accessibility and Screen Recording. ~/work was marked
  # as trusted in ~/.claude.json by hand on 2026-12-14; on a fresh machine,
  # accept the trust prompt in ~/work once.
  launchd.user.agents.claude-remote-control = {
    serviceConfig = {
      ProgramArguments = [ "${claudeRemoteControl}" ];
      KeepAlive = true;
      RunAtLoad = true;
      # A crash loop (for example before the first login) retries once a
      # minute, not as fast as launchd allows.
      ThrottleInterval = 60;
      WorkingDirectory = agentHome;
      StandardOutPath = "${agentHome}/Library/Logs/claude-remote-control.log";
      StandardErrorPath = "${agentHome}/Library/Logs/claude-remote-control.log";
      EnvironmentVariables = {
        HOME = agentHome;
        PATH = "${agentHome}/.local/bin:/etc/profiles/per-user/jsp/bin:/run/current-system/sw/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin";
      };
    };
  };

  # Read-only MCP search over the Obsidian vault, for Executor Cloud through
  # https://obsidian.hogwarts.dev/mcp (added 2026-12-14). qmd gives query,
  # get, multi_get, status and metadata, and it writes no notes. A user
  # agent, because the vault is in jsp's home and the index in ~/.cache/qmd.
  launchd.user.agents.vault-mcp.serviceConfig = {
    ProgramArguments = [ "${vaultMcp}" ];
    KeepAlive = true;
    RunAtLoad = true;
    ThrottleInterval = 30;
    WorkingDirectory = agentHome;
    StandardOutPath = "${agentHome}/Library/Logs/vault-mcp.log";
    StandardErrorPath = "${agentHome}/Library/Logs/vault-mcp.log";
    EnvironmentVariables = {
      HOME = agentHome;
      PATH = "/usr/bin:/bin";
    };
  };

  # The voice service for the desk phone, see `mirror` above. Log:
  # ~/Library/Logs/mirror.log.
  launchd.user.agents.mirror.serviceConfig = {
    ProgramArguments = [ "${mirror}" ];
    KeepAlive = true;
    RunAtLoad = true;
    ThrottleInterval = 30;
    # No WorkingDirectory: launchd fails to start a job whose directory is
    # missing, before the wrapper can log that the clone is missing.
    StandardOutPath = "${agentHome}/Library/Logs/mirror.log";
    StandardErrorPath = "${agentHome}/Library/Logs/mirror.log";
    EnvironmentVariables = {
      HOME = agentHome;
      # The Executor connection "desk phone calendar" for the 800 briefing:
      # Google calendar reads only. An id, not a secret; the token is in
      # ~/Library/Application Support/mirror/executor-token.json (0600).
      MIRROR_EXECUTOR_CONNECTION = "88862d93-b69f-4e16-a8a8-021851dc5652";
      PATH = "/usr/bin:/bin:/usr/sbin:/sbin";
    };
  };

  home-manager.users.jsp.imports = [
    # A function, so that lib is home-manager's (it has lib.hm).
    (
      { lib, ... }:
      {
        # qmd's collections and models. qmd 2.x takes a lock file next to the
        # real path of index.yml on every command, and writes the resolved
        # models into it, so it cannot be a symlink into the read-only Nix store
        # (the CLI then fails with SQLITE_CANTOPEN). Activation copies it in as
        # a plain file at each switch. The models are qmd 2.9's defaults, named
        # here so qmd has no reason to rewrite the file. On remus the file is
        # not managed.
        home.activation.qmdConfig =
          let
            qmdConfig = pkgs.writeText "qmd-index.yml" ''
              collections:
                obsidian:
                  path: ${vaultDir}
                  pattern: "**/*.md"
                  context:
                    "": Main Notebook / Obsidian Workspace
              models:
                embed: hf:ggml-org/embeddinggemma-300M-GGUF/embeddinggemma-300M-Q8_0.gguf
                generate: hf:tobil/qmd-query-expansion-1.7B-gguf/qmd-query-expansion-1.7B-q4_k_m.gguf
                rerank: hf:ggml-org/Qwen3-Reranker-0.6B-Q8_0-GGUF/qwen3-reranker-0.6b-q8_0.gguf
            '';
          in
          lib.hm.dag.entryAfter [ "linkGeneration" ] ''
            run mkdir -p "$HOME/.config/qmd"
            run rm -f "$HOME/.config/qmd/index.yml"
            run install -m 0644 ${qmdConfig} "$HOME/.config/qmd/index.yml"
          '';

        # The shared qmd-update agent (nix/modules/home/configs.nix) runs once a
        # day. Executor searches the vault on dippet, so dippet indexes it every
        # hour. `update` and `embed` only read the notes that changed.
        launchd.agents.qmd-update.config.StartCalendarInterval = lib.mkForce [ { Minute = 0; } ];
      }
    )
  ];

  # Mute the speakers at every login. The agent plays pages and apps on a Mac
  # that sits in a room with people, so it must make no sound (owner,
  # 2026-12-14). A user agent, because only the desktop session owns the
  # output volume.
  #
  # Bluetooth is off on dippet (seen 2026-12-14), so AirPods on the same
  # iCloud account cannot switch to it. macOS keeps that state across
  # restarts; keep it off. Turning it on lets AirPods auto-connect here.
  launchd.user.agents.mute-speakers.serviceConfig = {
    ProgramArguments = [
      "/usr/bin/osascript"
      "-e"
      "set volume with output muted"
    ];
    RunAtLoad = true;
    # Again every 5 minutes: a login-time run can come before the audio
    # device is ready, and anything that unmutes later stays unmuted until
    # the next login otherwise.
    StartInterval = 300;
  };

  # The agent drives GUI apps, and a locked screen takes no clicks. So the
  # display never sleeps and the screen saver asks for no password (owner,
  # 2026-11-08, kept at the 2026-12-14 reset). FileVault stays on, so after a
  # restart someone must unlock dippet once at the machine before the agent
  # can use the GUI.
  power.sleep.display = "never";

  # The 04:00 switch runs from a launchd daemon, and macOS does not let that
  # write into another app's sandbox container. The shared TextEdit settings
  # live in ~/Library/Containers/com.apple.TextEdit, so `defaults write` failed
  # and aborted every nightly switch (Oct to Dec 2026). TextEdit settings do
  # not matter on dippet, so dippet sets none.
  system.defaults.CustomUserPreferences."com.apple.TextEdit" = lib.mkForce { };
  system.defaults.screensaver.askForPassword = lib.mkForce false;
  system.defaults.CustomUserPreferences."com.apple.screensaver".idleTime = 0;

  # Post-quantum age identity, made on first activation (see
  # ../../modules/system/age-identity). It lives in ~/.config so that jsp can
  # also edit secrets with it: agenix -i ~/.config/age/identity.pq. The SSH key
  # below stays until every secret has post-quantum recipients only.
  castle.ageIdentity = {
    enable = true;
    path = "/Users/jsp/.config/age/identity.pq";
    owner = "jsp:staff";
  };

  # Agenix identity path (use user SSH key on macOS)
  age.identityPaths = [ "/Users/jsp/.ssh/id_ed25519" ];

  # Agenix secrets for bore client.
  #
  # symlink = false for the same reason as atuin-key below.
  age.secrets.bore-token = {
    file = ../../../secrets/bore-token.age;
    path = "/Users/jsp/.config/bore/token";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # ANTHROPIC_API_KEY and MIRROR_PIN for the mirror agent. symlink = false for
  # the same reason as atuin-key below: the agent starts at login, which can
  # be before agenix refills /run/agenix after a boot.
  age.secrets.mirror-env = {
    file = ../../../secrets/mirror-env.age;
    path = "/Users/jsp/.config/mirror/env";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # Atuin encryption key for auto-login.
  #
  # symlink = false writes the key straight to `path` instead of symlinking it
  # into /run/agenix. macOS clears /private/var/run on every boot, and agenix
  # only refills it when activate-system runs about a minute later. In that
  # window the symlink dangles.
  #
  # A dangling key is not a soft failure for atuin. `atuin init zsh` calls
  # Settings::paths_ok(), which returns false if db_path, record_store_path,
  # key_path, or meta.db_path is a broken symlink. It then prints "Atuin
  # settings paths are broken" and emits no shell hooks, so every shell opened
  # in that window records no history for its whole life.
  age.secrets.atuin-key = {
    file = ../../../secrets/atuin-key.age;
    path = "/Users/jsp/.local/share/atuin/key";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # The Claude desktop app: computer use for GUI apps that Claude in Chrome
  # cannot reach, such as Discord. Chrome and Discord come from the shared
  # cask list in nix/darwin/default.nix.
  #
  # ego lite: a Chromium browser built for agents, with its own skill. Its
  # first-run onboarding links the skill into ~/.claude/skills/ego-browser and
  # links it again on each self-update. Home Manager must not manage that path:
  # its link check refuses a foreign symlink, and every switch would then fail.
  # Only what the agent box adds to the shared cask list in
  # nix/darwin/default.nix, which already gives it Chrome, Obsidian, Raycast,
  # Signal, Slack, Discord and the rest.
  #
  # t3-code: declared on 2026-12-23, after the copy that was installed by hand
  # was adopted with `brew install --cask --force t3-code`. Adopt a hand-placed
  # app that way before you add its cask here, or `brew bundle` stops at
  # "there is already an App at ..." and the switch at 04:00 fails. dippet does
  # not set `homebrew.onActivation.cleanup`, so a cask that nothing here
  # declares stays installed (alacritty and iterm2 on 2026-12-23). Docker
  # Desktop is the exception: the reset block below deletes /Applications/
  # Docker.app on every switch, whatever brew holds.
  homebrew.casks = [
    "claude"
    "ego-lite"
    "t3-code"
  ];

  # One-time cleanup of root-owned leftovers from before the 2026-12-14 reset
  # that jsp could not remove over SSH without sudo: the cloudflared tunnel
  # daemon (a hand-installed service with its token in the plist), Docker
  # Desktop's privileged helpers, and the Docker and Ollama apps. Each step is
  # a no-op once its target is gone, and nothing here uses the network.
  # Remove this block once `ls /Library/LaunchDaemons` on dippet shows none of
  # these files.
  system.activationScripts.postActivation.text = lib.mkAfter ''
    for plist in \
      /Library/LaunchDaemons/com.cloudflare.cloudflared.plist \
      /Library/LaunchDaemons/com.docker.socket.plist \
      /Library/LaunchDaemons/com.docker.vmnetd.plist; do
      if [ -e "$plist" ]; then
        echo "dippet reset: removing $plist"
        launchctl bootout system "$plist" 2>/dev/null || true
        rm -f "$plist"
      fi
    done
    # macOS App Management can refuse to delete an app bundle, even as root.
    # A refusal must not stop activation before the pmset lines below.
    rm -f /Library/PrivilegedHelperTools/com.docker.vmnetd \
      /Library/PrivilegedHelperTools/com.docker.socket \
      || echo "dippet reset: could not remove the Docker helpers"
    for app in /Applications/Docker.app /Applications/Ollama.app; do
      if [ -e "$app" ]; then
        rm -rf "$app" || echo "dippet reset: could not remove $app"
      fi
    done

    # dippet must stay reachable: never sleep, standby or auto-power-off. The
    # shared darwin config sets `pmset -c sleep 0` and `standbydelay 86400`,
    # but standby/autopoweroff can still kick in after the delay and drop
    # Tailscale, and with it every Remote Control session.
    pmset -c standby 0
    pmset -c autopoweroff 0
    pmset -c disksleep 0
    pmset -c displaysleep 0
    pmset -c womp 1
  '';

  # Set the hostname
  networking.hostName = "dippet";
  networking.computerName = "Dippet";
}
