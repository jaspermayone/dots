# nix/modules/services/techspot-kiosk/default.nix
# Usage metrics for the TechSpot check-in kiosk (a Power Apps canvas app at WIT,
# repo ~/dev/school/dxc/power-platform/techspot-kiosk).
#
# The kiosk logs each check-in and each feedback tap to Dataverse. A scheduled
# flow in that tenant, "[QK2] Telemetry sync", posts the new rows to ingest.py
# here, which upserts them into Postgres. Grafana reads Postgres and shows the
# "TechSpot Kiosk" dashboard.
#
#   Power Automate ─HTTPS─> alastor Traefik ─tailnet─> nymphadora:9481 ─> Postgres <─ Grafana
#
# Nothing is pulled from the school tenant, so no Entra app registration is
# needed. The flow authenticates with a bearer token (tokenFile). The same
# token lives in the flow definition, which only the flow owner can read.
#
# Needs the telemetry module on the same host, for Grafana.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.atelier.services.techspot-kiosk;

  python = pkgs.python3.withPackages (ps: [ ps.psycopg ]);

  # The unit tests run at build time, so a broken parser fails the deploy
  # before it reaches the host.
  ingest = pkgs.runCommand "techspot-kiosk-ingest" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    cp ${./ingest.py} ingest.py
    cp ${./test_ingest.py} test_ingest.py
    python3 -m unittest -q test_ingest
    install -Dm444 ${./ingest.py} $out/ingest.py
  '';
in
{
  options.atelier.services.techspot-kiosk = {
    enable = lib.mkEnableOption "TechSpot kiosk usage metrics (ingest service, Postgres, Grafana dashboard)";

    port = lib.mkOption {
      type = lib.types.port;
      default = 9481;
      description = ''
        Port for the ingest service. It is opened on tailscale0 only: alastor
        proxies https://<telemetry host>/ingest/kiosk here, and
        the tailnet policy (jaspermayone/infra) grants tag:ingress this port on nymphadora.
      '';
    };

    tokenFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        File holding the bearer token that the sync flow sends (one line, 32
        characters or more). flows/telemetry-sync/create-flow.py in the kiosk
        repo writes the same value into the flow.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.postgresql = {
      enable = true;
      package = pkgs.postgresql_17;
      ensureDatabases = [ "techspot" ];
      ensureUsers = [
        {
          name = "techspot";
          ensureDBOwnership = true;
        }
        # Grafana connects over the socket with peer auth, as its own unix
        # user. ingest.py grants it SELECT on the kiosk tables.
        { name = "grafana"; }
      ];
    };

    users.users.techspot = {
      isSystemUser = true;
      group = "techspot";
    };
    users.groups.techspot = { };

    systemd.services.techspot-kiosk-ingest = {
      description = "TechSpot kiosk metrics ingest";
      after = [
        "network-online.target"
        "postgresql.target"
      ];
      requires = [ "postgresql.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      environment = {
        KIOSK_LISTEN = "0.0.0.0:${toString cfg.port}";
        KIOSK_DSN = "dbname=techspot host=/run/postgresql";
        KIOSK_TOKEN_FILE = "%d/token";
      };
      serviceConfig = {
        ExecStart = "${python}/bin/python3 ${ingest}/ingest.py";
        User = "techspot";
        Group = "techspot";
        LoadCredential = "token:${cfg.tokenFile}";
        Restart = "on-failure";
        RestartSec = "10s";

        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        SystemCallArchitectures = "native";
      };
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ cfg.port ];

    services.grafana.provision = {
      datasources.settings.datasources = [
        {
          name = "TechSpot Kiosk";
          uid = "techspot-kiosk";
          type = "grafana-postgresql-datasource";
          # A path means a unix socket. Peer auth maps the grafana unix user
          # to the grafana role, so no password exists to leak.
          url = "/run/postgresql";
          user = "grafana";
          jsonData = {
            database = "techspot";
            sslmode = "disable";
            postgresVersion = 1700;
          };
        }
      ];
      dashboards.settings.providers = [
        {
          name = "techspot-kiosk";
          folder = "TechSpot Kiosk";
          folderUid = "techspot-kiosk";
          type = "file";
          disableDeletion = true;
          updateIntervalSeconds = 30;
          options.path = ./dashboards;
        }
      ];
    };
  };
}
