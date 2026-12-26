# rosmerta runbook (Open WebUI Claude chat for guests)

rosmerta runs [Open WebUI](https://openwebui.com) so that Jasper's roommates can use Claude with
their own accounts, not his claude.ai account. The config is `nix/hosts/rosmerta/` and
`nix/modules/services/chat/`.

| | |
|---|---|
| VM | pve01, VMID 169, vnet `hserv` (VLAN 20), 2 cores, 8 GB, 60 GB (grown from 30 GB on 2026-12-14) |
| Address | 10.100.20.73/24, static |
| Name | rosmerta.hogwarts.internal, a static A record on the DCs |
| URL | https://chat.hogwarts.dev (public, through alastor's Traefik) |
| Sign-in | Authentik only, application `open-webui`, groups `claude-guests` and `claude-admins` |
| Model | Claude, through Anthropic's OpenAI-compatible API, with a key from a separate Console workspace |
| State | `/var/lib/private/open-webui` (DynamicUser). No backup. |

VMID 169 and 10.100.20.73 are not checked against pve01 or the network. Check both before the
first run. If one changes, change it in `proxmox_vm_specs`, in
`nix/hosts/rosmerta/configuration.nix`, in `flake.nix` and in this table.

```mermaid
flowchart LR
  guest[Guest browser] -->|HTTPS| traefik[alastor Traefik]
  guest -->|OIDC sign-in| ak[Authentik a.hogwarts.dev]
  traefik -->|tailnet, tcp:3000| owui[Open WebUI on rosmerta]
  owui -->|guest workspace key| api[api.anthropic.com]
  owui -->|no credential| mcp[Shared MCP servers]
```

## Why its own VM

- Not nymphadora: guests, and the MCP servers that their chats call, stay apart from the internal
  services.
- Not alastor: it has about 10 of its 11 GB in use and fronts production.

## Spend

The `$200` monthly promo credit belongs to the Console org. Guests use a key from a separate
workspace with its own monthly spend limit. That limit is the only cap: Open WebUI has none. Do not
use the `claude-api-env` key here.

## 1. Console

1. Make a workspace, for example `guests`, and set its monthly spend limit.
2. Make an API key in that workspace. A workspace key needs no `anthropic-workspace-id` header.

## 2. Authentik

1. Make an OAuth2/OpenID provider: confidential client, redirect URI
   `https://chat.hogwarts.dev/oauth/oidc/callback`, scopes `openid`, `email`, `profile`. The
   default `profile` mapping sends the `groups` claim.
2. Make the application with the slug `open-webui` and that provider.
3. Make the groups `claude-guests` and `claude-admins`. Bind both to the application, so nobody
   else can start a sign-in.
4. Put yourself in `claude-admins` and the roommates in `claude-guests`.

## 3. Provision and install

`provision-nixos.yml` and the `ad-member` module come with the howler work. Run this only after
that work is on main. From `ansible/` on remus:

```bash
ansible-playbook provision-nixos.yml -e vm_name=rosmerta
```

Add the A record `rosmerta.hogwarts.internal` if the playbook did not, and deploy:

```bash
deploy .#rosmerta
```

The chat stays off in this deploy, and the build warns about it. The deploy makes the host's age
key.

## 4. Join the tailnet

```bash
sudo tailscale up --advertise-tags=tag:app
```

`tag:ingress -> tag:app` already allows `tcp:3000`, so the tailnet policy needs no change.

## 5. The secret

1. Copy the public key from `/var/lib/agenix/identity.pq.pub` on rosmerta (the default of
   `castle.ageIdentity.path`) to `secrets/recipients/rosmerta.pq`.
2. Make the env file:

   ```bash
   cd secrets && agenix -e open-webui-env.age -i ~/.config/age/identity.pq -i ~/.config/age/identity.classic
   ```

   ```
   OPENAI_API_KEYS=sk-ant-...
   OAUTH_CLIENT_ID=<from Authentik>
   OAUTH_CLIENT_SECRET=<from Authentik>
   WEBUI_SECRET_KEY=<openssl rand -hex 32>
   ```

3. `git add` both files (the flake sees tracked files only), commit, and deploy rosmerta again.
   The first build of open-webui runs on the guest and takes a while. Its vite frontend build
   was OOM-killed twice at 4 GB, once with a 4 GB swap file on, so the VM has 8 GB, a 4 GB swap
   file and `max-jobs = 1`. The first install made the host without the swap file and the job
   limit: before that first chat deploy, make the swap file by hand (`fallocate -l 4G
   /var/lib/swapfile`, `mkswap`, `swapon`) and deploy with `-- --max-jobs 1`.
4. Deploy alastor for the `chat.toml` route.

## 6. First sign-in

Sign in first yourself and check that you are an admin. Then check:

- The model list shows the Claude models. If it is empty, the connection to
  `https://api.anthropic.com/v1` failed: read `journalctl -u open-webui`.
- Admin Settings > Integrations shows the shared MCP servers. A chat can use them when the model
  uses native function calling.

## Skills

Open WebUI has its own Skills, which import a `SKILL.md`. They are in its database, not in Nix.

1. Workspace > Skills > Import, and upload `~/dev/skills/skills/playful-analogies/SKILL.md`.
2. Set its access to all users, and attach it to the Claude model.

A guest can then type `$playful-analogies`, or Claude loads it when a question asks for one.

## Shared MCP servers

`atelier.services.chat.mcpServers` in `nix/hosts/rosmerta/configuration.nix` lists them. Every user
can use them. Add only servers that need no credential. A guest's tool call can do whatever the
server can do, so never add Executor or any server that holds Jasper's accounts.

## Open Terminal (files)

Claude makes files on a Linux container on rosmerta: [Open Terminal](https://github.com/open-webui/open-terminal),
`atelier.services.chat.terminal`. It has Python, LaTeX, pandoc and LibreOffice. Every new chat
starts with it selected, and the guest downloads files from the file browser in the chat.

- Each guest gets a Linux account and home (multi-user mode). This is not a security boundary
  between guests.
- The container reaches the public internet only. The `open-terminal-egress` nftables table drops
  LAN, tailnet and host traffic.
- The API key is made on the host in `/var/lib/open-terminal/` at the first start. It is not an
  agenix secret. To change it, delete `api-key` and restart `open-terminal-key`, `open-webui` and
  `podman-open-terminal`.
- `open-terminal-image` adds the TeX packages to the image on the host, once per image and
  package list. The first build takes some minutes. After that, a container start is fast.
- While the container is down, every chat with the terminal selected fails with "Terminal
  unavailable".
- The base image is pinned by digest. To upgrade, change `terminal.image`.
- `open-terminal-watchdog` checks `/health` every minute and restarts a container that runs but
  does not answer. nymphadora probes https://chat.hogwarts.dev/health and alerts after 5 minutes.

## Privacy

An Open WebUI admin can read every chat. The guests know this.
