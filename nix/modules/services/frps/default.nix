{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atelier.services.frps;
  escapedDomain = lib.strings.replaceStrings [ "." ] [ "\\." ] cfg.domain;
in
{
  options.atelier.services.frps = {
    enable = lib.mkEnableOption "frp server for tunneling services";

    bindAddr = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0";
      description = "Address to bind frp server to";
    };

    bindPort = lib.mkOption {
      type = lib.types.port;
      default = 7000;
      description = "Port for frp control connection";
    };

    vhostHTTPPort = lib.mkOption {
      type = lib.types.port;
      default = 7080;
      description = "Port for HTTP virtual host traffic";
    };

    allowedTCPPorts = lib.mkOption {
      type = lib.types.listOf lib.types.port;
      default = lib.lists.range 20000 20099;
      example = [
        20000
        20001
        20002
        20003
        20004
      ];
      description = "TCP port range to allow for TCP tunnels (default: 20000-20099)";
    };

    allowedUDPPorts = lib.mkOption {
      type = lib.types.listOf lib.types.port;
      default = lib.lists.range 20000 20099;
      example = [
        20000
        20001
        20002
        20003
        20004
      ];
      description = "UDP port range to allow for UDP tunnels (default: 20000-20099)";
    };

    authToken = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Authentication token for clients (deprecated: use authTokenFile)";
    };

    authTokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to file containing authentication token";
    };

    domain = lib.mkOption {
      type = lib.types.str;
      example = "tun.hogwarts.channel";
      description = "Base domain for subdomains (e.g., *.tun.hogwarts.channel)";
    };

    enableTraefik = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Automatically configure Traefik reverse proxy for wildcard domain";
    };

    statusPort = lib.mkOption {
      type = lib.types.port;
      default = 8401;
      description = ''
        Localhost port for bore-auth, which serves the dashboard and its data.

        The dashboard used to read the frps admin API directly, so that API had
        to be routed to the internet. It is unauthenticated and can delete
        proxies. bore-auth republishes only the fields the page renders, and
        the admin API stays on localhost.
      '';
    };

    auth = {
      enable = lib.mkEnableOption ''
        Authentik sign-in for tunnels started with `bore --auth`.

        Only tunnels that ask for it are gated; every other tunnel stays open
        to whoever has the URL, as before.

        Authentik needs one provider for this, made in its web interface:
        a Proxy Provider in "Forward auth (domain level)" mode, with the
        authentication URL `https://a.hogwarts.dev` and the cookie domain set
        to the tunnel domain. Domain level, not single application: tunnel
        hostnames change with every tunnel, so no fixed external host can be
        named. Bind it to the embedded outpost
      '';

      outpostAddr = lib.mkOption {
        type = lib.types.str;
        default = "http://127.0.0.1:9000";
        description = ''
          The Authentik embedded outpost that decides who a visitor is. This
          is the same outpost the other protected services on this host use,
          so a gated tunnel shares their session.

          Two things need it: bore-auth calls its forward-auth endpoint, and
          Traefik routes /outpost.goauthentik.io to its root so the sign-in
          flow can come back.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.authToken != null || cfg.authTokenFile != null;
        message = "Either authToken or authTokenFile must be set for frps";
      }
    ];

    # Open firewall ports for frp control connection and TCP/UDP tunnels
    networking.firewall.allowedTCPPorts = [ cfg.bindPort ] ++ cfg.allowedTCPPorts;
    networking.firewall.allowedUDPPorts = cfg.allowedUDPPorts;

    # frp server service
    systemd.services.frps =
      let
        tokenConfig =
          if cfg.authTokenFile != null then
            ''
              auth.tokenSource.type = "file"
              auth.tokenSource.file.path = "${cfg.authTokenFile}"
            ''
          else
            ''auth.token = "${cfg.authToken}"'';

        configFile = pkgs.writeText "frps.toml" ''
          bindAddr = "${cfg.bindAddr}"
          bindPort = ${toString cfg.bindPort}
          vhostHTTPPort = ${toString cfg.vhostHTTPPort}

          # Dashboard and Prometheus metrics
          webServer.addr = "127.0.0.1"
          webServer.port = 7400
          enablePrometheus = true

          # Authentication token - clients need this to connect
          auth.method = "token"
          ${tokenConfig}

          # Subdomain support for *.${cfg.domain}
          subDomainHost = "${cfg.domain}"

          # Allow port ranges for TCP/UDP tunnels
          allowPorts = [
            { start = 20000, end = 20099 }
          ]

          # Custom 404 page
          custom404Page = "${./404.html}"

          # Logging
          log.to = "console"
          log.level = "info"

          # Must stay last: in TOML every key after a table header belongs to
          # that table, so anything below would be read as plugin config.
          ${lib.optionalString cfg.auth.enable ''
            # Tell bore-auth about proxies as they come and go, so it never has
            # to poll the admin API to find out what is gated.
            [[httpPlugins]]
            name = "bore-auth"
            addr = "127.0.0.1:${toString cfg.statusPort}"
            path = "/.frp/hook"
            ops = ["NewProxy", "CloseProxy"]
          ''}
        '';
      in
      {
        description = "frp server for ${cfg.domain} tunneling";
        after = [ "network.target" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "simple";
          Restart = "on-failure";
          RestartSec = "5s";
          ExecStart = "${pkgs.frp}/bin/frps -c ${configFile}";
        };
      };

    # bore-auth serves the dashboard and its data, and decides which tunnels
    # need a sign-in. It runs whether or not auth.enable is set, because the
    # dashboard depends on it either way.
    systemd.services.bore-auth = {
      description = "Tunnel status API and authentication gate for ${cfg.domain}";
      after = [
        "network.target"
        "frps.service"
      ];
      wantedBy = [ "multi-user.target" ];

      environment = {
        LISTEN_ADDR = "127.0.0.1:${toString cfg.statusPort}";
        FRPS_API_URL = "http://127.0.0.1:7400";
        BASE_DOMAIN = cfg.domain;
        OUTPOST_URL = "${cfg.auth.outpostAddr}/outpost.goauthentik.io/auth/traefik";
        DASHBOARD_FILE = "${./dashboard.html}";
      };

      serviceConfig = {
        Type = "simple";
        Restart = "on-failure";
        RestartSec = "5s";
        ExecStart = "${pkgs.bore-auth}/bin/bore-auth";

        # It reads two localhost HTTP APIs and one file from the store, and
        # holds no state of its own.
        DynamicUser = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
        ];
      };
    };

    # Traefik dynamic config fragment (file provider)
    environment.etc."traefik/conf.d/frps.toml" = lib.mkIf cfg.enableTraefik {
      source = (pkgs.formats.toml { }).generate "frps.toml" {
        http = {
          # bore-auth answers per request whether this tunnel needs a sign-in.
          # A tunnel that did not ask for one gets a 200 and the visitor goes
          # straight through; a gated one gets whatever Authentik said, which
          # is normally a redirect to the login page.
          #
          # The key is dropped, not emptied, when auth is off: a null dynamic
          # attribute name is skipped, whereas an empty attribute set would
          # still be written out as a bare [http.middlewares] table.
          ${if cfg.auth.enable then "middlewares" else null} = {
            frps-auth.forwardAuth = {
              address = "http://127.0.0.1:${toString cfg.statusPort}/.auth/check";
              authResponseHeaders = [
                "X-authentik-username"
                "X-authentik-groups"
                "X-authentik-email"
                "X-authentik-name"
                "X-authentik-uid"
                "X-authentik-jwt"
                "X-authentik-meta-jwks"
                "X-authentik-meta-outpost"
                "X-authentik-meta-provider"
                "X-authentik-meta-app"
                "X-authentik-meta-version"
              ];
              # bore-auth decides from the host, which only reaches it in the
              # X-Forwarded-Host header Traefik adds.
              trustForwardHeader = true;
            };
          };

          routers = {
            frps-dashboard = {
              rule = "Host(`${cfg.domain}`)";
              entryPoints = [ "websecure" ];
              tls = {
                certResolver = "cloudflare";
                domains = [
                  {
                    main = cfg.domain;
                    sans = [ "*.${cfg.domain}" ];
                  }
                ];
              };
              middlewares = [ "hsts" ];
              service = "frps-dashboard";
            };
            frps-tunnels = {
              rule = "HostRegexp(`^.+\\.${escapedDomain}$`)";
              entryPoints = [ "websecure" ];
              tls = {
                certResolver = "cloudflare";
                domains = [
                  {
                    main = "*.${cfg.domain}";
                    sans = [ cfg.domain ];
                  }
                ];
              };
              middlewares = [ "hsts" ] ++ lib.optional cfg.auth.enable "frps-auth";
              service = "frps-tunnels";
              priority = 1;
            };
          }
          // lib.optionalAttrs cfg.auth.enable {
            # The sign-in flow returns to the tunnel's own host, so the outpost
            # must be reachable there. This must outrank frps-tunnels, or the
            # callback would be tunnelled to the user's laptop instead.
            frps-outpost = {
              rule = "HostRegexp(`^.+\\.${escapedDomain}$`) && PathPrefix(`/outpost.goauthentik.io`)";
              entryPoints = [ "websecure" ];
              tls = {
                certResolver = "cloudflare";
                domains = [
                  {
                    main = "*.${cfg.domain}";
                    sans = [ cfg.domain ];
                  }
                ];
              };
              middlewares = [ "hsts" ];
              service = "frps-authentik-outpost";
              priority = 30;
            };
          };

          services = {
            # The dashboard is served by bore-auth, not by frps. The frps admin
            # API is unauthenticated and can delete proxies, so it stays on
            # localhost and bore-auth republishes only what the page renders.
            frps-dashboard.loadBalancer.servers = [
              { url = "http://127.0.0.1:${toString cfg.statusPort}"; }
            ];
            frps-tunnels.loadBalancer.servers = [
              { url = "http://127.0.0.1:${toString cfg.vhostHTTPPort}"; }
            ];
          }
          // lib.optionalAttrs cfg.auth.enable {
            frps-authentik-outpost.loadBalancer.servers = [
              { url = cfg.auth.outpostAddr; }
            ];
          };
        };
      };
    };
  };
}
