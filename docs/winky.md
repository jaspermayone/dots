# winky runbook (wrapvm agent desktop)

winky runs [wrapvm](https://github.com/tobi/wrapvm): a Linux desktop (XFCE) with one shared
Google Chrome, agent-browser and agent-desktop. Agents drive the browser and the desktop. You
watch and take over in the voxl viewer. The config is `nix/hosts/winky/` and
`nix/modules/services/wrapvm/`.

| | |
|---|---|
| VM | pve01, VMID 168, vnet `hserv` (VLAN 20), 4 cores, 4 GB, 60 GB |
| Address | 10.100.20.72/24, static |
| Name | winky.hogwarts.internal, a static A record on the DCs |
| Viewer | https://winky.wildebeest-stargazer.ts.net (tailnet only, voxl password) |
| Image | `ghcr.io/tobi/wrapvm@sha256:ce37fe17…` (`:desktop` on 2026-11-19), under podman |
| State | podman volumes `wrapvm-workspace` (repos, Chrome profile) and `wrapvm-state` (viewer password) |

VMID 168 and 10.100.20.72 are not checked against pve01 or the network. Check both, and check
that pve01 has 8 GB available (4 GB for winky plus the playbook's 4 GB reserve), before
the first run.

```mermaid
flowchart LR
  you[Browser on a tailnet device] -->|HTTPS, tailnet| serve[tailscale serve :443]
  serve -->|127.0.0.1:6080| voxl[voxl viewer]
  subgraph container[wrapvm container, bridge wrapvm0, 10.89.42.0/24]
    voxl --> desk[XFCE + shared Chrome]
    agent[claude / codex / pi] --> desk
  end
  desk -->|allowed| net[Public internet]
  desk -. dropped by nftables .-> lan[LAN, tailnet, host]
```

## Why this shape

- **Not a Mac:** the image is linux/amd64 only, and Google Chrome has no Linux arm64 build.
- **Not hedwig:** a browser that agents drive on the open internet must not share a host with
  Executor's stored credentials.
- **One container, not smolvm per directory:** upstream's `./wrapvm` makes one smolvm machine per
  project directory on your own machine. Here there is one long-lived desktop, and you clone repos
  into its workspace.
- **Egress filter:** the Smolfile's `block_private` exists only under smolvm. The
  `wrapvm-egress` nftables table rebuilds it. The container reaches the public internet and public DNS
  resolvers, and nothing on the LAN (the DCs share VLAN 20), the tailnet or the host.

## 1. Provision and install

`provision-nixos.yml` and the `ad-member` module come with the howler work. Run this only after
that work is on main. From `ansible/` on remus:

```bash
ansible-playbook provision-nixos.yml -e vm_name=winky
```

Then add the A record `winky.hogwarts.internal` if the playbook did not, and deploy:

```bash
deploy .#winky
```

The first start pulls a large image. Watch it with `journalctl -fu podman-wrapvm`.

## 2. Join the tailnet

```bash
sudo tailscale up --advertise-tags=tag:app
sudo systemctl restart wrapvm-tailscale-serve
```

## 3. Use it

All helpers need root:

```bash
sudo wrapvm-url              # the viewer sign-in link; swap its host for the tailnet name
sudo wrapvm-install-agents   # pi, oh-my-pi, codex and claude, as in the Smolfile's init
sudo wrapvm-shell            # zsh as `user` in /home/user/workspace
```

`wrapvm-install-agents` installs into the container layer. Run it again after each restart or
image change. Repos and the Chrome profile are in the workspace volume, so they stay.

Credentials: under smolvm, the host injects the GitHub header and the guest never sees the
token. Here, anything you log in with inside the container is stored in the container, and an
agent there can read it. Use a fine-grained GitHub token for only the repos the agents need.

## 4. Check the egress filter

From `sudo wrapvm-shell`:

```bash
curl -sI https://example.com | head -1      # works
curl -m 5 http://10.100.20.10 ; echo $?     # times out: the DC is on the LAN
curl -m 5 http://100.100.100.100 ; echo $?  # times out: tailnet
```

## Upgrade

The `desktop` tag moves on every upstream push. Read the upstream commits, take the new index
digest, change `image` in the module, and deploy.
