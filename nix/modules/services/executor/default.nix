# Executor (executor.sh, github.com/UsefulSoftwareCo/executor): one MCP
# endpoint that holds the API keys and OAuth grants for every connected
# account, so agents reach those accounts without seeing the credentials.
#
# It is the upstream self-host image run under podman. The image holds its
# own database (PGlite), so there is no Postgres or Redis to declare. All
# state is in the named volume `executor-data` (/app/data): the database, the
# apps, and the generated auth-secret.key and encryption.key. Lose the volume,
# or the encryption key in it, and every stored credential is gone. Back up
# the whole volume, with the container stopped, before every image bump.
#
# Upstream ships betas several times a day (beta.59 to beta.63 in three days,
# 2026-11-17..19), so the tag is pinned and bumped on purpose. Upgrade: back
# up the volume, change `image`, deploy. The volume carries over.
#
# Egress: the container runs agent-supplied app code and makes API calls for
# it. It sits on its own podman bridge, and the `executor-egress` nftables
# table lets it reach the public internet only: no LAN (the hogwarts DCs and
# pve01 share VLAN 20), no tailnet, no host. Upstream also blocks private
# fetches inside the app (EXECUTOR_APPS_ALLOW_PRIVATE_FETCH=false); this is
# the second wall. Open a private range on purpose with `allowPrivate`.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atelier.services.executor;
  podman = "${config.virtualisation.podman.package}/bin/podman";
  tailscale = "${config.services.tailscale.package}/bin/tailscale";
  bridge = "executor0";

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
in
{
  options.atelier.services.executor = {
    enable = lib.mkEnableOption "Executor, the MCP integration server";

    image = lib.mkOption {
      type = lib.types.str;
      default = "ghcr.io/usefulsoftwareco/executor-selfhost:2.0.0-beta.63";
      description = "Self-host image, pinned to an exact tag. Never :beta.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 4400;
      description = ''
        Port Executor listens on, published on host loopback only. The only
        way in from other machines is `tailscale serve`.
      '';
    };

    publicUrl = lib.mkOption {
      type = lib.types.str;
      example = "https://hedwig.wildebeest-stargazer.ts.net";
      description = ''
        BETTER_AUTH_URL: the origin people and MCP clients use. Sign-in breaks
        unless the scheme, host and port match exactly.
      '';
    };

    subnet = lib.mkOption {
      type = lib.types.str;
      default = "10.89.43.0/24";
      description = "Subnet of the container's own podman network.";
    };

    gateway = lib.mkOption {
      type = lib.types.str;
      default = "10.89.43.1";
      description = ''
        Host side of that network. A connection to the loopback publish
        reaches the container from this address, so it is the trusted proxy.
      '';
    };

    allowPrivate = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "10.100.20.62/32" ];
      description = ''
        Private addresses or CIDRs the container may reach, for an app that
        wraps a lab API. Everything else private stays dropped. Upstream's
        own private-fetch block also needs EXECUTOR_APPS_ALLOW_PRIVATE_FETCH.
      '';
    };

    tailscaleServe = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Publish the port on the tailnet as https://<host>.<tailnet>.ts.net
        with `tailscale serve`. Tailscale terminates TLS with its own cert.
      '';
    };

    extraEnv = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        EXECUTOR_APP_WORKERS = "16";
      };
      description = "More EXECUTOR_* settings. See executor.sh/docs/run/self-host.";
    };
  };

  config = lib.mkIf cfg.enable {
    virtualisation.podman.enable = true;
    virtualisation.oci-containers.backend = "podman";

    # The network must exist before the container, with this bridge name and
    # subnet: the egress table matches the bridge, and a stale network would
    # leave the container outside it. `podman network create` never updates
    # an existing network, so a mismatch fails the unit (and the deploy)
    # instead of running unfiltered.
    systemd.services.executor-network = {
      description = "podman network for Executor";
      before = [ "podman-executor.service" ];
      requiredBy = [ "podman-executor.service" ];
      path = [ pkgs.jq ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        want="${bridge} ${cfg.subnet}"
        if ${podman} network exists executor; then
          got=$(${podman} network inspect executor | jq -r '.[0].network_interface + " " + .[0].subnets[0].subnet')
          if [ "$got" != "$want" ]; then
            echo "podman network executor is '$got', want '$want'."
            echo "Stop podman-executor, run 'podman network rm executor', deploy again."
            exit 1
          fi
        else
          ${podman} network create --disable-dns --interface-name ${bridge} \
            --subnet ${cfg.subnet} --gateway ${cfg.gateway} executor
        fi
      '';
    };

    virtualisation.oci-containers.containers.executor = {
      image = cfg.image;
      ports = [ "127.0.0.1:${toString cfg.port}:${toString cfg.port}" ];
      volumes = [ "executor-data:/app/data" ];
      environment = {
        PORT = toString cfg.port;
        BETTER_AUTH_URL = cfg.publicUrl;
        # Auth routes are rate limited per client IP. Every request arrives
        # from tailscale serve through the loopback publish, so from the
        # bridge gateway.
        EXECUTOR_TRUSTED_PROXIES = cfg.gateway;
        # Updates come from this file, not from a nag in the UI.
        EXECUTOR_NO_UPDATE_CHECK = "1";
        DO_NOT_TRACK = "1";
      }
      // cfg.extraEnv;
      extraOptions = [
        # Upstream runs the image with --init.
        "--init"
        "--network=executor"
        # Public resolvers, not the host's: the host asks the hogwarts DCs,
        # and the container must not reach them.
        "--dns=1.1.1.1"
        "--dns=9.9.9.9"
      ];
    };

    # Priority -10 runs before the NixOS firewall and netavark's tables. A
    # drop here is final. Replies to connections the host opened (the
    # loopback publish) are established, so they pass, and the NixOS firewall
    # accepts established traffic too.
    networking.nftables.enable = true;
    networking.nftables.tables.executor-egress = {
      family = "inet";
      content = ''
        chain forward {
          type filter hook forward priority filter - 10; policy accept;
          ${lib.concatMapStrings (dst: "iifname \"${bridge}\" ip daddr ${dst} accept\n") cfg.allowPrivate}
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

    # `tailscale serve --bg` writes its config into tailscaled's state, so
    # this is idempotent. A failed unit at activation makes deploy-rs roll
    # the whole deploy back, so every failure here logs and exits 0: before
    # the first `tailscale up`, and when the tailnet has no HTTPS certs (the
    # CLI then waits on a prompt, hence the timeout). Restart the unit after
    # fixing either.
    systemd.services.executor-tailscale-serve = lib.mkIf cfg.tailscaleServe {
      description = "Publish Executor on the tailnet";
      after = [
        "tailscaled.service"
        "podman-executor.service"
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
        if ! timeout 30 ${tailscale} serve --yes --bg --https=443 http://127.0.0.1:${toString cfg.port}; then
          echo "tailscale serve failed or timed out; check that the tailnet has HTTPS certificates, then restart this unit"
        fi
      '';
    };
  };
}
