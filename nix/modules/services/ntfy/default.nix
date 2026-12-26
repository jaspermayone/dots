# nix/modules/services/ntfy/default.nix
# Self-hosted ntfy push notification server, behind Traefik.
#
# Wraps the upstream services.ntfy-sh module. That module runs ntfy with
# DynamicUser, so its state is in /var/lib/private/ntfy-sh (users, tokens,
# message cache and attachments), which the /var/lib restic job already covers.
{
  lib,
  config,
  pkgs,
  ...
}:
let
  cfg = config.atelier.services.ntfy;
in
{
  options.atelier.services.ntfy = {
    enable = lib.mkEnableOption "ntfy push notification server";

    hostname = lib.mkOption {
      type = lib.types.str;
      example = "ntfy.example.com";
      description = "Public hostname for the ntfy server.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 2586;
      description = "Loopback port that ntfy listens on. Traefik terminates TLS in front of it.";
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = "/run/agenix/ntfy-env";
      description = ''
        Optional systemd EnvironmentFile for ntfy. Use it for declarative users
        and tokens (NTFY_AUTH_USERS, NTFY_AUTH_TOKENS, NTFY_AUTH_ACCESS), so the
        bcrypt hashes and tokens stay out of the Nix store. Without it, manage
        users on the host with `sudo ntfy user add`.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Probed and alerted on from nymphadora (nix/modules/system/probes).
    atelier.probes = [
      {
        url = "https://${cfg.hostname}/v1/health";
        service = "ntfy";
      }
    ];

    services.ntfy-sh = {
      enable = true;
      inherit (cfg) environmentFile;
      settings = {
        base-url = "https://${cfg.hostname}";
        listen-http = "127.0.0.1:${toString cfg.port}";
        # Take the client IP from X-Forwarded-For, so rate limits apply per
        # client and not to Traefik's loopback address.
        behind-proxy = true;

        # Private server: nobody reads or writes a topic without an account or
        # a token. Grant topics per user with `ntfy access` or NTFY_AUTH_ACCESS.
        auth-default-access = "deny-all";
        enable-login = true;
        enable-signup = false;

        # The iOS app cannot get instant push from a self-hosted server. ntfy
        # sends a poll request (the topic hash only, no message text) through
        # ntfy.sh, which wakes the app through APNs. Android does not need it.
        upstream-base-url = "https://ntfy.sh";
      };
    };

    # Traefik dynamic config fragment (file provider). Traefik passes the
    # WebSocket and HTTP stream subscriptions through without extra settings.
    environment.etc."traefik/conf.d/ntfy.toml" = {
      source = (pkgs.formats.toml { }).generate "ntfy.toml" {
        http = {
          routers.ntfy = {
            rule = "Host(`${cfg.hostname}`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "ntfy";
          };
          services.ntfy.loadBalancer.servers = [
            { url = "http://127.0.0.1:${toString cfg.port}"; }
          ];
        };
      };
    };
  };
}
