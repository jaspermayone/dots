# wrapvm (github.com/tobi/wrapvm): a Linux desktop for agents. XFCE on Xvfb,
# one shared Google Chrome with CDP, agent-browser and agent-desktop, and the
# voxl viewer on :6080 so a person can watch and take over in a browser.
#
# Upstream boots the image under smolvm, one machine per project directory.
# Here it is one long-lived podman container instead, because the image is
# linux/amd64 only (Google Chrome has no Linux arm64 build) and so cannot run
# natively on the Apple silicon Macs. Upstream's container mode is the same
# image with `docker run`, so nothing in the image changes.
#
# The Smolfile's network policy (block_private) does not exist outside
# smolvm. The nftables table below rebuilds it: the container reaches the
# public internet and public DNS resolvers, and nothing else. No LAN (the
# hogwarts DCs share VLAN 20), no tailnet, no cloud metadata, no host ports.
# The rules match the bridge name, not the subnet, so a stale network cannot
# slip outside them.
#
# The tag `desktop` moves on every upstream push, so the image is pinned by
# digest. To upgrade: read the upstream commits, take the new index digest of
# ghcr.io/tobi/wrapvm:desktop, change `image`, deploy.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atelier.services.wrapvm;
  podman = "${config.virtualisation.podman.package}/bin/podman";
  tailscale = "${config.services.tailscale.package}/bin/tailscale";
  gateway = cfg.gateway;
  bridge = "wrapvm0";

  # The ranges smolvm's block_private closes, IPv4 only because the podman
  # network below has no IPv6.
  privateRanges = lib.concatStringsSep ", " [
    "0.0.0.0/8"
    "10.0.0.0/8"
    "100.64.0.0/10" # CGNAT: the tailnet
    "127.0.0.0/8"
    "169.254.0.0/16" # link-local: cloud metadata
    "172.16.0.0/12"
    "192.168.0.0/16"
    "224.0.0.0/4"
  ];

  helpers = pkgs.symlinkJoin {
    name = "wrapvm-helpers";
    paths = [
      (pkgs.writeShellScriptBin "wrapvm-shell" ''
        exec ${podman} exec -it -u user -w /home/user/workspace wrapvm zsh -l "$@"
      '')
      (pkgs.writeShellScriptBin "wrapvm-url" ''
        # Prints the viewer's sign-in link. Replace its host with the tailnet
        # name; the password part stays the same.
        exec ${podman} exec -u user wrapvm wrap-desktop url
      '')
      (pkgs.writeShellScriptBin "wrapvm-install-agents" ''
        # The Smolfile's first-start init, by hand. It installs into the
        # container layer, so run it again after the container is recreated
        # (every restart and every image change).
        exec ${podman} exec wrapvm /opt/wrap/bin/wrap-entrypoint \
          mise use --global --pin --yes --jobs 4 -- \
          pi@latest github:can1357/oh-my-pi@latest codex@latest claude@latest
      '')
    ];
  };
in
{
  options.atelier.services.wrapvm = {
    enable = lib.mkEnableOption "wrapvm, the agent desktop container";

    image = lib.mkOption {
      type = lib.types.str;
      # ghcr.io/tobi/wrapvm:desktop on 2026-11-19 (upstream 41e3b0b).
      default = "ghcr.io/tobi/wrapvm@sha256:ce37fe171a34f5aaf357a68c818dd54dd7fcd54f5889b2c22ab04b3c76d6e314";
      description = "The desktop image, pinned by digest. Never the bare tag.";
    };

    subnet = lib.mkOption {
      type = lib.types.str;
      default = "10.89.42.0/24";
      description = "Subnet of the container's own podman network.";
    };

    gateway = lib.mkOption {
      type = lib.types.str;
      default = "10.89.42.1";
      description = "Host side of that network.";
    };

    viewerHost = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "winky.example.ts.net";
      description = ''
        The host name the viewer is reached by through a proxy, such as
        tailscale serve. voxl answers only for 127.0.0.1 and refuses any other
        Host header with a 403, so the name must be passed in.
      '';
    };

    tailscaleServe = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Publish the viewer as https://<host>.<tailnet>.ts.net with
        `tailscale serve`. voxl still asks for its password.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Without viewerHost, voxl answers 403 to every request through
    # tailscale serve, and the serve unit cannot see that.
    warnings = lib.optional (cfg.tailscaleServe && cfg.viewerHost == null) ''
      atelier.services.wrapvm: tailscaleServe is on but viewerHost is unset.
      The viewer will answer 403 on the tailnet name. Set viewerHost to
      <host>.<tailnet>.ts.net.
    '';

    virtualisation.podman.enable = true;
    virtualisation.oci-containers.backend = "podman";

    # The network must exist before the container, with this bridge name and
    # subnet. `podman network create` never updates an existing network, so
    # a mismatch fails the unit (and the deploy) instead of running with a
    # bridge the egress table does not match.
    systemd.services.wrapvm-network = {
      description = "podman network for wrapvm";
      before = [ "podman-wrapvm.service" ];
      requiredBy = [ "podman-wrapvm.service" ];
      path = [ pkgs.jq ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        want="${bridge} ${cfg.subnet}"
        if ${podman} network exists wrapvm; then
          got=$(${podman} network inspect wrapvm | jq -r '.[0].network_interface + " " + .[0].subnets[0].subnet')
          if [ "$got" != "$want" ]; then
            echo "podman network wrapvm is '$got', want '$want'."
            echo "Stop podman-wrapvm, run 'podman network rm wrapvm', deploy again."
            exit 1
          fi
        else
          ${podman} network create --disable-dns --interface-name ${bridge} \
            --subnet ${cfg.subnet} --gateway ${gateway} wrapvm
        fi
      '';
    };

    virtualisation.oci-containers.containers.wrapvm = {
      image = cfg.image;
      # Loopback only. tailscale serve is the way in from other machines.
      ports = [ "127.0.0.1:6080:6080" ];
      volumes = [
        # Repos and agent-browser.json. The Chrome profile lives here too
        # (below), so sign-ins survive a container restart.
        "wrapvm-workspace:/home/user/workspace"
        # The viewer password, so a saved link keeps working.
        "wrapvm-state:/var/lib/wrap-desktop"
      ];
      environment = {
        WRAP_DESKTOP_CHROME_PROFILE = "/home/user/workspace/.wrap-chrome";
      }
      // lib.optionalAttrs (cfg.viewerHost != null) {
        WRAP_DESKTOP_VOXL_ARGS = "--allowed-hosts=${cfg.viewerHost}";
      };
      extraOptions = [
        "--network=wrapvm"
        # Public resolvers, not the host's: the host asks the hogwarts DCs,
        # which would let an agent list every internal name.
        "--dns=1.1.1.1"
        "--dns=9.9.9.9"
        # Chrome crashes tabs with the default 64 MB /dev/shm. /dev/shm pages
        # count against --memory, so keep it at a third of the cap.
        "--shm-size=1g"
        # The Smolfile gives the machine 4 CPUs and 8 GB. winky has 4 GB for
        # now, because pve01 is short on RAM (proxmox.yml). Leave the VM some.
        "--cpus=3"
        "--memory=3g"
      ];
    };

    # smolvm's block_private, rebuilt. Priority -10 runs these before the
    # NixOS firewall and before netavark's own rules, and a drop here is
    # final. Replies to connections the host opened (the viewer through the
    # loopback publish) are established, so they pass. IPv6 is dropped
    # whole: the network has none, and link-local fe80:: would reach the host.
    networking.nftables.enable = true;
    networking.nftables.tables.wrapvm-egress = {
      family = "inet";
      content = ''
        chain forward {
          type filter hook forward priority filter - 10; policy accept;
          iifname "${bridge}" ip daddr { ${privateRanges} } drop
          iifname "${bridge}" meta nfproto ipv6 drop
        }
        chain input {
          type filter hook input priority filter - 10; policy accept;
          iifname "${bridge}" ct state established,related accept
          iifname "${bridge}" drop
        }
      '';
    };

    # Same shape as the Executor module. A failed unit at activation makes
    # deploy-rs roll the deploy back, so every failure logs and exits 0:
    # before the first `tailscale up`, and when the tailnet has no HTTPS
    # certs (the CLI then waits on a prompt, hence the timeout).
    systemd.services.wrapvm-tailscale-serve = lib.mkIf cfg.tailscaleServe {
      description = "Publish the wrapvm viewer on the tailnet";
      after = [
        "tailscaled.service"
        "podman-wrapvm.service"
      ];
      wants = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [
        pkgs.jq
        pkgs.coreutils
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        TimeoutStartSec = 60;
      };
      script = ''
        state=$(timeout 10 ${tailscale} status --json | jq -r .BackendState)
        if [ "$state" != "Running" ]; then
          echo "tailscale is '$state', not Running; run tailscale up, then restart this unit"
          exit 0
        fi
        if ! timeout 30 ${tailscale} serve --yes --bg --https=443 http://127.0.0.1:6080; then
          echo "tailscale serve failed or timed out; check that the tailnet has HTTPS certificates, then restart this unit"
        fi
      '';
    };

    environment.systemPackages = [ helpers ];
  };
}
