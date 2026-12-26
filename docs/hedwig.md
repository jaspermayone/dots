# hedwig runbook (Executor MCP server)

hedwig runs [Executor](https://executor.sh), the self-host image. Executor keeps the API keys and
OAuth grants for connected accounts, and gives agents one MCP endpoint. The config is
`nix/hosts/hedwig/` and `nix/modules/services/executor/`.

| | |
|---|---|
| VM | pve01, VMID 167, vnet `hserv` (VLAN 20) |
| Address | 10.100.20.71/24, static |
| Name | hedwig.hogwarts.internal, a static A record on the DCs |
| URL | https://hedwig.wildebeest-stargazer.ts.net (tailnet only) |
| MCP endpoint | https://hedwig.wildebeest-stargazer.ts.net/mcp |
| Image | `ghcr.io/usefulsoftwareco/executor-selfhost:2.0.0-beta.63`, under podman |
| State | podman volume `executor-data` (`/app/data` in the container) |

The name is not `floo`: that is the n8n VM (VMID 152, 10.100.20.126). VMID 167 and
10.100.20.71 are not used in this repo, but they are not checked against pve01 or the network. Check both before the
first run. If one changes, change it in `proxmox_vm_specs`, in
`nix/hosts/hedwig/configuration.nix` and in this table.

```mermaid
flowchart LR
  client[MCP client on a tailnet device] -->|HTTPS, tailnet| serve[tailscale serve :443 on hedwig]
  serve -->|http 127.0.0.1:4400| exec[Executor container on executor0]
  exec --> vol[(executor-data volume)]
  exec -->|API calls, public only| apis[Connected services]
  exec -. dropped by nftables .-> lan[LAN, tailnet, host]
```

## Why a VM and not alastor

alastor has about 10G of its 11G RAM in use, sits in swap and fronts production. Executor can run
up to 64 app isolates with a 256 MB limit each. It also holds every connected credential, so it
gets its own host and no public route.

## 1. Provision and install

`provision-nixos.yml` and the `ad-member` module come with the howler work. Run this only after
that work is on main.

From `ansible/` on remus:

```bash
ansible-playbook provision-nixos.yml -e vm_name=hedwig
```

Then add the A record `hedwig.hogwarts.internal` if the playbook did not, and deploy:

```bash
deploy .#hedwig
```

## 2. Join the tailnet

On hedwig, once:

```bash
sudo tailscale up --advertise-tags=tag:app
sudo systemctl restart executor-tailscale-serve
```

`tag:app` is already in the grant from your own devices, so the ACL needs no change. The tailnet
must have HTTPS certificates turned on, or `tailscale serve --https` fails.

## 3. First sign-in

Open the URL. The first person to finish setup becomes the owner. Do this right after the
install: until then, anyone on the tailnet who opens the page first gets the owner account.

Point a client at the MCP endpoint, for example in Claude Code:

```bash
claude mcp add --transport http executor https://hedwig.wildebeest-stargazer.ts.net/mcp
```

## Egress

The container is on its own podman bridge, `executor0`. The `executor-egress` nftables table
lets it reach the public internet and nothing else: no LAN, no tailnet, no host. It uses public
DNS resolvers, not the DCs. To let one app call a lab API, add the address to
`atelier.services.executor.allowPrivate`, and set `EXECUTOR_APPS_ALLOW_PRIVATE_FETCH=true` in
`extraEnv`.

Test it from the host:

```bash
sudo podman exec executor sh -c 'wget -qO- -T 5 https://example.com >/dev/null && echo public ok'
sudo podman exec executor sh -c 'wget -qO- -T 5 http://10.100.20.10 || echo lan blocked'
```

The image may not have `wget`. If not, test from a sign-in and an app call.

## Backups

The volume holds the database and the generated `auth-secret.key` and `encryption.key`. Without
the encryption key, the stored credentials cannot be read. There is no automatic backup yet. Take
one by hand before every image change:

Stop the container first. A copy of a running PGlite database can be half written.

```bash
sudo systemctl stop podman-executor
sudo podman volume export executor-data > executor-data-$(date +%F).tar
sudo systemctl start podman-executor
```

## Upgrade

Upstream ships betas several times a day. Pick a tag from
https://github.com/UsefulSoftwareCo/executor/releases, back up the volume, change `image` in the
module, and deploy.
