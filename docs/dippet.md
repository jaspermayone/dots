# dippet: the agent box

dippet is a Mac mini that runs Claude Code all the time. Use it to start and
talk to agent sessions from the Claude mobile app or from claude.ai/code when
remus is not with you. Each session runs on dippet, in `~/work`, and can use a
real Google Chrome window and GUI apps such as Discord.

```mermaid
flowchart LR
  phone[Claude mobile app or claude.ai/code] -->|Remote Control| rc[claude remote-control<br/>launchd user agent]
  rc --> work[~/work]
  rc -->|Claude in Chrome| chrome[Google Chrome<br/>signed-in profile]
  desktop[Claude desktop app<br/>computer use] --> discord[Discord and other GUI apps]
```

dippet also holds a copy of the Obsidian vault and serves a read-only search
over it to Executor Cloud:

```mermaid
flowchart LR
  ex[Executor Cloud] -->|HTTPS + bearer key| traefik[alastor Traefik<br/>obsidian.hogwarts.dev]
  traefik -->|tailnet :8766| qmd[qmd mcp --http<br/>vault-mcp agent]
  qmd --> vault[(~/Obsidian/Jasper)]
  vault <-->|LiveSync| couch[CouchDB on riddle]
  couch <--> remus[Obsidian on remus]
```

## What Nix manages

`nix/hosts/dippet/default.nix` declares:

- `launchd.user.agents.claude-remote-control`: runs
  `claude remote-control --name dippet --permission-mode auto --chrome` in
  `~/work`, and starts it again if it stops. It installs Claude Code with the
  official installer if `~/.local/bin/claude` is missing. Claude Code updates
  itself. Log: `~/Library/Logs/claude-remote-control.log`.
- The Claude desktop app (`claude` cask), plus Chrome and Discord from the
  shared cask list.
- No display sleep and no screen-saver password, because a locked screen takes
  no clicks. The Mac never sleeps.
- `launchd.user.agents.vault-mcp`: qmd's own HTTP MCP server (`qmd mcp
  --http`), one process that keeps the models loaded, on dippet's tailnet
  address, port 8766. Read-only: query, get, multi_get, status and metadata.
  Log: `~/Library/Logs/vault-mcp.log`.
- `~/.config/qmd/index.yml` (the vault collection) and an hourly `qmd-update`
  that indexes and embeds the notes that changed.
- `nix-darwin-upgrade`: at 04:00 dippet switches to `origin/main` of this repo.
  A push to `main` is therefore a deploy to dippet.

## Set up once by hand

Nix cannot do these steps. Do them after the first switch, in the desktop
session: use Screen Sharing over the tailnet (`vnc://dippet`).

1. Open Terminal on dippet, run `cd ~/work && ~/.local/bin/claude`, and run
   `/login`. Do this in the desktop session, not over SSH: Claude Code keeps
   its login in the login keychain, and an SSH session can write it where the
   launchd agent does not read it. `~/work` was marked as trusted by hand on
   2026-12-14. If `claude` asks about trust, accept it.
2. Restart the agent: `launchctl kickstart -k gui/$(id -u)/org.nixos.claude-remote-control`.
   Check `~/Library/Logs/claude-remote-control.log`, and check that "dippet"
   shows in the Claude app's session list.
3. The skills. `sk` links the shared skills into `~/.claude/skills`, and it
   needs the repo: `gh repo clone jaspermayone/skills ~/dev/skills --
   --recurse-submodules`, then `sk sync`. Without it the agent runs with the
   three skills that Home Manager and ego lite own, and it does not say so.
   `ls -1 ~/.claude/skills | wc -l` gives 93 on 2026-12-23, the same as remus.
   Nix cannot do this step: an activation script must do no network I/O.
4. In Chrome on dippet, sign in to the accounts the agent may use, install the
   Claude in Chrome extension, and sign in to it.
5. Open the Claude desktop app, sign in, and turn on computer use. Grant it
   Accessibility and Screen Recording in System Settings > Privacy & Security.
6. Sign in to Discord in the Discord app.
7. The vault. Open Obsidian, create an empty vault at `~/Obsidian/Jasper`,
   install Self-hosted LiveSync, and connect it to `obsdsync.hogwarts.dev`
   with the same settings as remus (end-to-end passphrase and path
   obfuscation are on). Choose "Fetch" (from the remote), never "Rebuild".
   Then turn on LiveSync mode, so notes stay current while Obsidian runs.
8. Build the first index in Terminal: `qmd update && qmd embed`. The first
   `embed` downloads the embedding model.
9. Check the MCP: `curl http://dippet:8766/health` from another tailnet
   machine returns `ok`.
10. mirror, the voice service for the desk phone (extension 7000): run
   `git clone https://github.com/jaspermayone/mirror.git ~/dev/mirror`, then
   `launchctl kickstart -k gui/$(id -u)/org.nixos.mirror`. The first start
   downloads Python, the packages and the speech models, so it takes a few
   minutes. `~/Library/Logs/mirror.log` shows `Uvicorn running` when it is
   ready. Update it later with `git pull` in `~/dev/mirror` and the same
   kickstart.

After a restart, FileVault asks for the password once before macOS logs in.
Until someone unlocks it at the Mac, no session runs: before the unlock,
Tailscale and Screen Sharing are not running either.

Most GUI apps come from the shared cask list in `nix/darwin/default.nix`
(Chrome, Obsidian, Raycast, Signal, Slack, Discord and more), and dippet adds
`claude`, `ego-lite` and `t3-code`. A cask that nothing in the flake declares stays
installed, because dippet does not set `homebrew.onActivation.cleanup`
(alacritty and iterm2 on 2026-12-23). Docker Desktop is the exception: the
reset block in `nix/hosts/dippet/default.nix` deletes `/Applications/Docker.app`
on every switch. To declare an app that was installed by hand,
adopt it first with `brew install --cask --force <cask>`: without that,
`brew bundle` stops at "there is already an App at ..." and the switch at 04:00
fails.

## Security

The agent runs as `jsp` in auto mode. It can use everything that `jsp` on
dippet can use: the `gh` token, every site that Chrome is signed in to, and
`~/.ssh/id_ed25519`. That key opens every agenix secret that lists `dippet` or
`all` in `secrets/secrets.nix`, not only the ones dippet declares. Keep logins
on dippet to the accounts that the agent needs.

The `gh` token can push to `jaspermayone/dots`. dippet switches to `main` at
04:00, so a push from the agent is a deploy to dippet, as root. It also reaches
alastor at the next deploy from remus. The 04:00 updater also builds what jsp's
clone of this repo holds, and the agent can change that clone. So on dippet the
agent can reach root. This is accepted for now. To close it, give dippet a `gh` token with no
push right to this repo, and fetch the updates into a root-owned clone.

Discord does not allow automated user accounts ("self-bots") in its terms of
service. Driving your own account with computer use can get it flagged. For
regular automation, use a Discord bot account.

## History

Until 2026-12-14 dippet ran Ollama for FundingFindr, the Obsidian and MBTA MCP
proxies, crane app checks, forks-sync, a Spindle runner (retired July 2026),
Postgres apps behind cloudflared tunnels, and a Hermes agent. The reset removed
all of them. The data that was kept is on remus in
`~/Backups/dippet-2026-12-14`.
