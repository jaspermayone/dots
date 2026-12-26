# dots

The Nix flake for every machine I own: NixOS servers, nix-darwin Macs, a NixOS laptop, Home
Manager, plain dotfiles and agenix secrets.

This is a personal config, not a framework. Read it, copy from it, but do not expect it to build
for you: two flake inputs are private repos, and the secrets open only with my keys.

## Where to look

| You want | Go to |
|---|---|
| Shell, git, SSH, agent config (Home Manager) | `nix/modules/home/`, `nix/home/default.nix` |
| Plain dotfiles (espanso, karabiner, VS Code, Claude Code) | `configs/` |
| macOS system settings | `nix/darwin/` |
| One machine | `nix/hosts/<name>/` |
| A service (Traefik, Authentik, telemetry, restic, ...) | `nix/modules/services/<name>/` |
| A custom package | `nix/packages/<name>/` |
| Overlays, builders, deploy nodes | `flake.nix` |
| Secrets and who can open them | `secrets/secrets.nix` |
| Runbooks for one host | `docs/` |

DNS zones are in `jaspermayone/dns`. The Ansible lab, the UniFi gateway rules and the tailnet policy
are in `jaspermayone/infra`. Both are private.

## Status

<img src="https://img.shields.io/website?label=alastor&up_color=green&up_message=online&down_message=offline&url=https%3A%2F%2Falastor.hogwarts.channel%2Fstatus%2Falastor">
<img src="https://img.shields.io/website?label=remus&up_color=green&up_message=online&down_message=offline&url=https%3A%2F%2Falastor.hogwarts.channel%2Fstatus%2Fremus">
<img src="https://img.shields.io/website?label=dippet&up_color=green&up_message=online&down_message=offline&url=https%3A%2F%2Falastor.hogwarts.channel%2Fstatus%2Fdippet">

*Status badges run through alastor — if all badges are red, alastor is probably down. See [Status monitoring](#status-monitoring).*

## Hosts

| Host | Platform | Description |
|------|----------|-------------|
| **alastor** | NixOS (aarch64) | VPS hub (Mad-Eye Moody) — Traefik, tunnels (frps/bore), status API, Tangled Knot git server, Spindle CI, Atuin server, Authentik, strings, DocuSeal, Bluesky PDS, ntfy |
| **remus** | Darwin (aarch64) | MacBook Pro M4 — daily driver |
| **dippet** | Darwin (aarch64) | Mac Mini — always-on Claude Code agent box (Remote Control, Chrome, computer use). See [docs/dippet.md](docs/dippet.md) |
| **luna** | NixOS (x86_64) | Razer Blade Stealth 13 laptop, dual boot with Windows (lovegood). Hyprland + Plasma, Stylix. Install: [docs/luna-install.md](docs/luna-install.md) |
| **nymphadora** | NixOS (x86_64) | Internal services VM (Proxmox) — Traefik compose stacks, telemetry, SSSD |
| **mrm-staging** | NixOS (x86_64) | MentorDb staging VM — `sandbox.madrivermentoring.com` via alastor → Traefik → Tailscale |
| **mrm-prod** | NixOS (x86_64) | MentorDb production VM — `madrivermentoring.com` via alastor → Traefik → Tailscale |
| **hedwig** | NixOS (x86_64) | Executor MCP server VM (Proxmox), tailnet only — see `docs/hedwig.md` |
| **winky** | NixOS (x86_64) | wrapvm agent desktop VM (Proxmox), tailnet only — see `docs/winky.md` |
| **rosmerta** | NixOS (x86_64) | Open WebUI Claude chat for guests (Proxmox), `chat.hogwarts.dev` via alastor, Authentik only. See `docs/rosmerta.md` |
| **howler** | NixOS (x86_64) | Asterisk PBX VM (Proxmox, VLAN 20) for the desk phones. Runbook: [docs/howler.md](docs/howler.md) |
| **arthur** | NixOS (x86_64) | phish.directory production VM (Proxmox, VLAN 20): Rails and PostgreSQL in Docker, `phish.directory` via alastor → Traefik → Tailscale. Runbook: [docs/arthur.md](docs/arthur.md) |

Hosts reach each other over Tailscale. `mrm-*` use the lightweight `mkNixosServer` builder (no Home Manager); everything else gets the full Home Manager setup.

### Domain structure

- `alastor.hogwarts.channel` — alastor services (status API, etc.)
- `remus.hogwarts.channel` / `dippet.hogwarts.channel` — reverse proxy via Tailscale
- `tun.hogwarts.channel` — bore/frp tunnels; `*.tun.hogwarts.channel` for dynamic tunnel subdomains
- `knot.jaspermayone.com` — Tangled Knot git server
- `*.spindle.hogwarts.dev` — Spindle CI runners (see [docs/spindle.md](docs/spindle.md))
- `atuin.hogwarts.dev` — Atuin server

## Deployment

### NixOS hosts (deploy-rs)

```bash
deploy .#alastor        # or any other node in deploy.nodes
```

Nodes are in `flake.nix` (`deploy.nodes`). Each one has comments that say why its flags are set.
SSH goes over Tailscale as `jsp` with sudo. `scripts/deploy <host>` wraps `nixos-rebuild` as an
alternative.

### Macs (nix-darwin)

```bash
darwin-rebuild switch --flake ~/dev/dots#remus   # or #dippet
nrs                                              # the same through nh
```

First-time bootstrap:

```bash
curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix | sh -s -- install
git clone https://github.com/jaspermayone/dots.git ~/dev/dots
cd ~/dev/dots
nix run nix-darwin -- switch --flake .#remus
```

## Secrets (agenix)

Secrets are age-encrypted and committed to git. Most use post-quantum age keys (`age1pq1...`, one file per key in `secrets/recipients/`), and the secrets that dippet reads still use classic keys until dippet has a PQ key. age refuses to mix the two key types in one secret. Keys and secret declarations live in `secrets/secrets.nix`.

```bash
cd secrets
agenix -e <name>.age -i ~/.config/age/identity.pq -i ~/.config/age/identity.classic   # create/edit a secret
agenix -r -i ~/.config/age/identity.pq -i ~/.config/age/identity.classic              # re-key after a key change
```

agenix reads only `~/.ssh/id_*` by default, so pass both identities with `-i`. `identity.classic` is remus-only: it opens the classic secrets in place of an SSH key file.

Adding a host: enable `castle.ageIdentity` and deploy it once. The first activation writes its PQ key to `/var/lib/agenix/identity.pq.pub`. Copy that to `secrets/recipients/<host>.pq`, add it to the secrets it needs in `secrets/secrets.nix`, re-key, commit, then deploy again.

## Custom packages

Each package is one folder in `nix/packages/`, added to `pkgs` by the overlay in `flake.nix`.
A nightly GitHub Action (`update-packages.yml`) bumps versions and hashes.

## Adding a new host

1. Create `nix/hosts/<name>/`: `configuration.nix` and `hardware-configuration.nix` for NixOS, `default.nix` for Darwin.
2. Add its PQ key to `secrets/secrets.nix` and re-key (see "Secrets (agenix)").
3. Register it in `flake.nix`: `nixosConfigurations` with `mkNixos` or `mkNixosServer` and a `deploy.nodes` entry, or `darwinConfigurations` with `mkDarwin`.
4. Add its tailnet address to `nix/tailnet.json` and to `tailscale/hosts.json` in `jaspermayone/infra`.
5. Add DNS in `jaspermayone/dns` if it needs a public name.

## Status monitoring

The `nix/modules/services/status` module on alastor drives the badges above:

- A systemd timer checks local systemd services every minute, pings remote hosts (remus, dippet) over Tailscale, and writes markers to `/var/lib/status/`.
- A small HTTP server (behind Traefik) serves:
  - `GET /status` — full JSON (host, timestamp, per-service booleans)
  - `GET /status/<host>` — `200 ok` / `503 offline` (shields.io badge target; HEAD supported)
  - `GET /status/service/<name>` — same, for individual systemd services

## nh and garbage collection

[`nh`](https://github.com/nix-community/nh) is on every host. It wraps the rebuild
commands with nix-output-monitor progress and prints an `nvd` diff of the new
generation.

```bash
nh darwin switch                 # macs   (alias: nrs)
nh os switch                     # nixos  (alias: nrs)
nh clean all --keep 3 --keep-since 4d   # alias: nhc
nh search <package>
```

Where it comes from:

| | Module | `NH_FLAKE` |
|---|---|---|
| NixOS | `nix/modules/system/nh.nix` (system, all hosts) | `git+ssh://git@github.com/jaspermayone/dots` |
| Macs | `programs.nh` in `nix/home/default.nix` (user) | `~/dev/dots` |

Garbage collection runs automatically on every host, as root:

- **NixOS** — `nh clean all --keep 3 --keep-since 4d`, Sunday 04:00, with a 30 minute
  jitter. The unit runs at idle CPU and IO priority so it cannot starve the services
  on alastor. Configured in `nix/modules/system/nh.nix`.
- **Macs** — `nix.gc` in `nix/darwin/default.nix`, Sunday 03:15,
  `--delete-older-than 30d`. nix-darwin 26.05 has no `programs.nh` module, and
  `nix-collect-garbage` has no "keep the last N generations" guard, so the Macs go by
  age alone and keep a longer window.

Rollback stays available either way. Run `nhc` for an immediate clean.

## Useful commands

```bash
nix flake check                  # validate the flake and the deploy-rs checks
nix fmt                          # format nix files (nixfmt-tree)
nix flake update                 # update inputs
scripts/check.sh                 # fast checks: format and the Claude hook tests
```

## Credits

Parts of this repo come from other people's configs. Thank you to:

- **[Kieran Klukas](https://github.com/taciturnaxolotl)**, [taciturnaxolotl/dots](https://github.com/taciturnaxolotl/dots):
  the `bore` client and `bore-auth`, the frps dashboard, the `castle` backup CLI and restic module,
  the deferred `tailscaled` restart, and the fail2ban ban settings. alastor also runs Kieran's
  [l4](https://github.com/taciturnaxolotl/l4) and [img](https://tangled.org/dunkirk.sh/img).
- **[Mat Manna](https://github.com/matmanna)**, [matmanna/dots](https://github.com/matmanna/dots):
  the pre-commit secret check, and the rule to never ban the tailnet in fail2ban.
- **[Luna](https://github.com/ImLunaHey)**, [ImLunaHey/nixos-configs](https://github.com/ImLunaHey/nixos-configs):
  the uptime probes, and deploys of an exact commit in `scripts/deploy`.

The license notices for the copied code are in [docs/third-party-licenses.md](docs/third-party-licenses.md).
