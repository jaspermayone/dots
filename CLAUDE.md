# CLAUDE.md

## What this repo is

A Nix flake (`flake.nix` and everything under `nix/`: `hosts/`, `modules/`, `home/`, `darwin/`,
`packages/`) that declares every NixOS server and nix-darwin Mac Jasper owns, plus the plain
dotfiles in `configs/` and the agenix secrets in `secrets/`. See `README.md` for the host table.

This repo is public, or will be. Never commit a plain-text secret, a person's private details or a
client's data. Internal addresses and hostnames are accepted here.

Related repos, both private: `jaspermayone/infra` (the Ansible lab, `unifi/`, the tailnet policy in
`tailscale/`, n8n and TRMNL) and `jaspermayone/dns` (OctoDNS zones). `nix/tailnet.json` is a copy of
`tailscale/hosts.json` in `infra`: change both in one step.

`jaspermayone-archive/dots-old` is the archived first version of this repo. Its history is not here.

## Workflow

Only Jasper commits here. Commit to `main` directly: no branch, worktree or PR unless Jasper asks
for one. Before you push, run `nix fmt`, `nix flake check` and the `adversarial-review` skill on the
unpushed commits.

## Commands

```bash
nix flake check                                   # validates the flake and the deploy-rs checks
nix fmt                                           # nixfmt-tree; run before every commit
deploy .#alastor                                  # deploy-rs to a NixOS host
darwin-rebuild switch --flake ~/dev/dots#remus    # Macs (alias: nrs)
scripts/deploy <host> [-l|-r <sha>|--boot|--test] # nixos-rebuild wrapper; -l: local flake, clean tree only; -r: one commit on origin/main
```

`scripts/check.sh` runs the fast checks (`nix fmt -- --ci` and the Claude hook tests), and the
Stop hook runs it. `nix flake check` and a successful build are the real gates: `nix flake check`
needs the remote linux builder, so it is not in `check.sh`.

`.githooks/pre-commit` stops a commit that adds a file to `secrets/` that is not age-encrypted, or a
credential that `gitleaks` finds. Turn it on once per clone: `git config core.hooksPath .githooks`.

## Secrets

```bash
cd secrets && agenix -e <name>.age -i ~/.config/age/identity.pq -i ~/.config/age/identity.classic   # create or edit
cd secrets && agenix -r -i ~/.config/age/identity.pq -i ~/.config/age/identity.classic              # re-key after a key change
```

Most secrets use post-quantum age keys (`age1pq1...`, files in `secrets/recipients/`), and the rest
use classic keys: the hosts' SSH keys, the jsp SSH key, and remus's own classic age key
(`~/.config/age/identity.classic`, `remus-classic`). agenix reads only `~/.ssh/id_*` by default, so
pass both identities with `-i`, or a secret fails to open. remus has no SSH key file for this: the
jsp key is in 1Password only. It stays a recipient of every classic secret, so it opens them if
remus is lost. The commands above are for remus. On another host, pass that host's own key with
`-i` in place of `identity.classic`. age refuses to mix the two key types in one secret. If remus is lost, the
admin PQ key in 1Password (Private vault, "agenix admin age identity (post-quantum)") opens every
PQ secret: save it to a file, pass it with `-i`, and re-key to the new remus key. The header of
`secrets/secrets.nix` says which secrets are still classic and why.

## Host placement

Do not put a new service or role on nymphadora because it is the always-on x86_64 box. Agents
did this often, and nymphadora collected things that did not belong there. Its role is fixed:
telemetry (Grafana, Prometheus, Loki, Tempo, the probes), the internal Traefik compose stacks
already on it, and SSSD. A change on nymphadora must fit that role.

- A new service gets its own small Proxmox VM, like hedwig, winky, rosmerta and howler, or goes
  on the host whose row in the `README.md` host table already covers it.
- Choose a host for what the service needs: where its inputs are, where its clients are, what it
  must reach. "It is up all the time" is not a reason.
- When no host fits, ask Jasper. Give a recommendation and the cost of a new VM.
- A change that every host gets (a module in `mkNixos` or `mkNixosServer`) is not placement and
  does not need this check.

## Architecture

`flake.nix` is the whole entry point. It defines three builders:

- `mkNixos` — full NixOS host with Home Manager, NUR, disko, agenix.
- `mkNixosServer` — headless variant with **no Home Manager**, used by `mrm-prod` and `mrm-staging`
  so dev tooling is never compiled on app servers.
- `mkDarwin` — nix-darwin plus `nix/darwin/` and Home Manager.

All three get `unstable-overlays`, which exposes `pkgs.unstable.*` and every custom package in
`nix/packages/` (one folder per package) as a top-level attribute (`pkgs.wut`, `pkgs.phial`, …). Package overrides that work
around upstream breakage live in that overlay with a comment saying when to remove them. Keep that
convention.

`nix/modules/` holds reusable modules in three groups: `services/` (service modules a host imports),
`system/` (NixOS and nix-darwin system modules) and `home/` (Home Manager modules). Own modules declare options under **`atelier.services.<name>`**
(`atelier.bore` for the bore client profile), and a host opts in by importing the module directory and
setting `atelier.services.<name>.enable = true`. Modules that only configure an upstream NixOS service
write `services.<name>` directly. A host's `configuration.nix` is therefore a list of module imports
plus host-specific settings.

`nix/home/default.nix` and `nix/darwin/default.nix` are single shared files, not per-host. Host divergence
belongs in `nix/hosts/<name>/`. `nix/modules/home/configs.nix` links the plain dotfiles in `configs/` into the
home directory; `isDarwin` (passed through `extraSpecialArgs`) is how it branches per platform.

Deploy targets in `deploy.nodes` carry non-obvious per-host flags — `remoteBuild`, disabled
`magicRollback`/`autoRollback`, custom `sshOpts`. Each one has a comment explaining the failure it
prevents. Do not "clean up" those flags without reading the comment.

## Conventions

- Nix comments carry operational history — why a version is pinned, which incident a setting
  prevents, when it is safe to remove. Match that when you add a workaround: state the reason and
  the removal condition.
- Every NixOS host with a deploy node builds its own system (`remoteBuild = true`) except `alastor`,
  a 2-core/11G VPS that fronts production traffic and sits in swap. Build its packages elsewhere:
  its deploy node has `remoteBuild = false`, so `deploy .#alastor` builds on remus's linux-builder
  and copies the closure (dippet has no builder). That VM starts when a build needs it and stops
  after 15 idle minutes (`nix/darwin/linux-builder.nix`). alastor sets `max-jobs = 0`, so a build
  there fails. Never turn either back on, and never pass `--remote-build`. A build on alastor takes
  the host down.
- `configs/claude/CLAUDE.md` is the source of the user's global `~/.claude/CLAUDE.md`: edit it here,
  not in `~`.
