# nix/modules/services/authentik/default.nix
# Authentik identity provider using nix-community/authentik-nix
{
  lib,
  config,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.atelier.services.authentik;
in
{
  imports = [ inputs.authentik-nix.nixosModules.default ];

  options.atelier.services.authentik = {
    enable = lib.mkEnableOption "Authentik identity provider";

    hostname = lib.mkOption {
      type = lib.types.str;
      example = "a.hogwarts.dev";
      description = "Hostname for the Authentik server.";
    };

    port = lib.mkOption {
      type = lib.types.int;
      default = 9000;
      description = "Internal HTTP port for Authentik.";
    };

    environmentFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        Path to environment file with Authentik secrets.
        Must contain:
          AUTHENTIK_SECRET_KEY=<50+ char random string>
          AUTHENTIK_POSTGRESQL__PASSWORD=<db password>
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Probed and alerted on from nymphadora (nix/modules/system/probes).
    atelier.probes = [
      {
        url = "https://${cfg.hostname}/-/health/live/";
        service = "authentik";
      }
    ];

    # authentik-nix's pnpm dependency hash for the 2026.8.5 web UI was
    # computed with upstream's pnpm; nixpkgs 26.05's pnpm 12.9.0 vendors the
    # same lockfile to a different hash. Same hash-drift problem as the old
    # Go vendorHash override. The scope override reaches every component
    # that links the frontend (rust, gopkgs, staticWorkdirDeps).
    services.authentik.authentikComponents =
      let
        scope = (inputs.authentik-nix.lib.mkAuthentikScope { inherit pkgs; }).overrideScope (
          final: prev: {
            authentikComponents = prev.authentikComponents // {
              frontend = prev.authentikComponents.frontend.overrideAttrs (old: {
                pnpmDeps = old.pnpmDeps.overrideAttrs (_: {
                  outputHash = "sha256-hzl7yNXHUyRYQgytZi2bz2mqg9yKn9QfaXbZumVeK48=";
                });
              });
            };
          }
        );
      in
      scope.authentikComponents;

    services.authentik = {
      enable = true;
      environmentFile = cfg.environmentFile;
      settings = {
        disable_startup_analytics = true;
        avatars = "initials";
        # Required from authentik 2026.11; scheme and host only.
        web.base_url = "https://${cfg.hostname}";
        # Bind HTTP to localhost only; Traefik handles TLS externally
        # Lists since authentik 2026.8: the Rust server reads these as
        # sequences and refuses a plain string.
        listen = {
          http = [ "127.0.0.1:${toString cfg.port}" ];
          https = [ "127.0.0.1:${toString (cfg.port + 443)}" ];
          metrics = [ "127.0.0.1:9300" ];
          # Trust Traefik (loopback) so authentik reads X-Forwarded-For
          # and sees the real client IP rather than 127.0.0.1.
          trusted_proxy_cidrs = [
            "127.0.0.0/8"
            "10.0.0.0/8"
            "172.16.0.0/12"
            "192.168.0.0/16"
            "::1/128"
            "fe80::/10"
          ];
        };
      };
    };

    # Traefik dynamic config fragment (file provider)
    environment.etc."traefik/conf.d/authentik.toml" = {
      source = (pkgs.formats.toml { }).generate "authentik.toml" {
        http = {
          routers.authentik = {
            rule = "Host(`${cfg.hostname}`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "authentik";
          };
          services.authentik.loadBalancer.servers = [
            { url = "http://127.0.0.1:${toString cfg.port}"; }
          ];
        };
      };
    };
  };
}
