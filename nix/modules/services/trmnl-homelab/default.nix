# nix/modules/services/trmnl-homelab/default.nix
# Homelab status for the TRMNL e-ink display (the BWRY device).
#
# A systemd timer runs push.py every 15 minutes. The script reads Prometheus,
# the Proxmox API, the TrueNAS API and the DNS log views, builds a small JSON
# payload and posts it to the webhook of the private TRMNL plugin "Homelab
# status". All traffic is outbound: the display never calls in.
#
# The plugin markup and the payload schema are in trmnl/homelab-status/.
#
# Each source is optional. A missing secret file turns its part of the screen
# to "n/a" and leaves the rest working. The webhook URL is the one secret that
# the job needs: it holds the plugin UUID, and anyone with it can write to the
# screen. The script never logs it.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.atelier.services.trmnl-homelab;

  stateDir = "/var/lib/trmnl-homelab";

  pushScript = pkgs.writers.writePython3 "trmnl-homelab-push" {
    # E501: the long lines are SQL and URLs. W503: black-style breaks.
    flakeIgnore = [
      "E501"
      "W503"
    ];
  } (builtins.readFile ./push.py);

  configFile = pkgs.writeText "trmnl-homelab.json" (
    builtins.toJSON {
      inherit (cfg)
        prometheusUrl
        tenants
        ramWarn
        poolWarn
        dnsCacheSeconds
        ;
      proxmox = {
        inherit (cfg.proxmox)
          host
          node
          pools
          backupMaxAgeHours
          verifyTls
          ;
      };
      truenas = {
        inherit (cfg.truenas) host role verifyTls;
      };
      dnsLogs = {
        inherit (cfg.dnsLogs)
          host
          user
          database
          tls
          ;
      };
      inherit (cfg) wireguard;
      takeover =
        if cfg.takeover == null then
          null
        else
          {
            inherit (cfg.takeover) deviceId hideItems;
            statePath = "${stateDir}/takeover.json";
          };
      cachePath = "${stateDir}/dns.json";
      seenPath = "${stateDir}/seen.json";
    }
  );

  credentials = [
    "webhook-url:${cfg.webhookUrlFile}"
  ]
  ++ lib.optional (cfg.proxmox.envFile != null) "pve-env:${cfg.proxmox.envFile}"
  ++ lib.optional (cfg.truenas.apiKeyFile != null) "truenas-key:${cfg.truenas.apiKeyFile}"
  ++ lib.optional (cfg.dnsLogs.passwordFile != null) "dnslogs-password:${cfg.dnsLogs.passwordFile}"
  ++ lib.optional (cfg.takeover != null) "trmnl-api-key:${cfg.takeover.apiKeyFile}";
in
{
  options.atelier.services.trmnl-homelab = {
    enable = lib.mkEnableOption "the homelab status push to the TRMNL webhook";

    webhookUrlFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        File with the webhook URL of the private plugin alone
        (https://trmnl.com/api/custom_plugins/<UUID>).
      '';
    };

    onCalendar = lib.mkOption {
      type = lib.types.str;
      default = "*:0/15";
      description = ''
        When the push runs. Every 15 minutes is 4 requests an hour, under the
        webhook limit of 12 an hour, and matches the 900 s refresh of the
        BWRY device. The screen shows "NO DATA" after 45 minutes without a
        push.
      '';
    };

    prometheusUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://127.0.0.1:9090";
    };

    tenants = lib.mkOption {
      description = ''
        One tile per tenant. Host names must match the `instance` labels of
        the `windows` and `blackbox_dns` jobs (without the port).
      '';
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            name = lib.mkOption { type = lib.types.str; };
            dcs = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              description = "Domain controllers, by FQDN.";
            };
            resolvers = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              description = "The DNS resolver pair, by FQDN.";
            };
          };
        }
      );
    };

    ramWarn = lib.mkOption {
      type = lib.types.int;
      default = 90;
      description = "Hypervisor RAM use (percent) above which the state is warn.";
    };

    poolWarn = lib.mkOption {
      type = lib.types.int;
      default = 80;
      description = "Pool use (percent) above which the state is warn. 80 is the ZFS performance cliff.";
    };

    dnsCacheSeconds = lib.mkOption {
      type = lib.types.int;
      default = 3600;
      description = "How long the 24 h DNS totals are reused. The query takes about 12 s on quibbler.";
    };

    takeover = lib.mkOption {
      default = null;
      description = ''
        Give the device to this plugin while the screen has red alerts.
        Yellow alone does not take over: those issues show in the normal
        rotation. After each good push, the job hides the playlist
        items in hideItems that are visible. When the alerts clear, it shows
        again only the items that it hid itself (state in takeover.json), so
        an item hidden by hand stays hidden. Without red alerts the
        playlist rotates as usual. Null turns this off: set it to null only while
        nothing is hidden, or show the hidden items by hand after.
      '';
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            apiKeyFile = lib.mkOption {
              type = lib.types.path;
              description = "File with a TRMNL account API key (Read and Content) for the device and the items.";
            };
            deviceId = lib.mkOption {
              type = lib.types.int;
              description = "TRMNL device id whose playlist has the items.";
            };
            hideItems = lib.mkOption {
              type = lib.types.listOf lib.types.int;
              description = "Playlist item ids to hide during red alerts. Do not list this plugin's own item.";
            };
          };
        }
      );
    };

    wireguard = lib.mkOption {
      default = null;
      description = ''
        The WireGuard edge: a Prometheus job that scrapes its node exporter,
        with the wireguard_* textfile metrics of vyos/talon. talon counts the
        active peers itself (vyos/talon/wireguard-prom.sh, 180 s window).
        Null leaves the WireGuard row at n/a.
      '';
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              default = "talon";
              description = "Name in the issue text, for example \"talon down\".";
            };
            job = lib.mkOption {
              type = lib.types.str;
              default = "talon";
              description = "Prometheus job name.";
            };
            staleSeconds = lib.mkOption {
              type = lib.types.int;
              default = 300;
              description = "Window in which the textfile timestamp must change. If it does not, the state is warn. talon writes it every minute.";
            };
          };
        }
      );
    };

    proxmox = {
      host = lib.mkOption {
        type = lib.types.str;
        example = "pve01.hogwarts.internal";
        description = "API host name. The pve exporter scrape uses the same name.";
      };
      node = lib.mkOption {
        type = lib.types.str;
        default = "pve01";
      };
      envFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          The env file of the pve exporter (PVE_USER, PVE_TOKEN_NAME,
          PVE_TOKEN_VALUE), for a PVEAuditor token. The job reads ZFS pool
          health and the vzdump task log with it. Null leaves pools and
          backups at n/a.
        '';
      };
      pools = lib.mkOption {
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              name = lib.mkOption { type = lib.types.str; };
              role = lib.mkOption { type = lib.types.str; };
            };
          }
        );
        default = [ ];
      };
      backupMaxAgeHours = lib.mkOption {
        type = lib.types.int;
        default = 36;
        description = "Age of the newest finished vzdump task above which the state is warn.";
      };
      verifyTls = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "pve01 serves its self-signed certificate (ansible: proxmox_validate_certs false).";
      };
    };

    truenas = {
      host = lib.mkOption {
        type = lib.types.str;
        example = "pensieve.hogwarts.internal";
      };
      role = lib.mkOption {
        type = lib.types.str;
        default = "NAS";
      };
      apiKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "File with a read-only TrueNAS API key alone. Null leaves the NAS pools out.";
      };
      verifyTls = lib.mkOption {
        type = lib.types.bool;
        default = false;
      };
    };

    dnsLogs = {
      host = lib.mkOption {
        type = lib.types.str;
        default = config.atelier.services.telemetry.quibblerMysql.host;
        defaultText = lib.literalExpression "config.atelier.services.telemetry.quibblerMysql.host";
      };
      user = lib.mkOption {
        type = lib.types.str;
        default = config.atelier.services.telemetry.quibblerMysql.user;
        defaultText = lib.literalExpression "config.atelier.services.telemetry.quibblerMysql.user";
      };
      database = lib.mkOption {
        type = lib.types.str;
        default = "dnslogs";
      };
      tls = lib.mkOption {
        type = lib.types.enum [
          "no-verify"
          "off"
        ];
        default = "no-verify";
        description = ''
          no-verify: TLS without a certificate check (quibbler has no
          certificate in this repo). off: plain TCP, like the Grafana
          datasource. Use off only if quibbler has no TLS at all, because
          the password then crosses the LAN in a form that can be guessed
          offline.
        '';
      };
      passwordFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          The password of the read-only Grafana account on quibbler. The job
          takes one connection of that account's MAX_USER_CONNECTIONS, so raise
          the grant by one (see telemetry quibblerMysql.maxUserConnections).
          Null leaves the DNS line at n/a.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.trmnl-homelab = {
      description = "Push homelab status to the TRMNL webhook";
      after = [
        "network-online.target"
        "prometheus.service"
      ];
      wants = [ "network-online.target" ];
      path = [ pkgs.mariadb.client ];
      # The timer runs it. On 2026-12-14 a deploy that changed both this unit
      # and Prometheus started it while Prometheus was still loading: it got
      # "connection refused", the switch failed with exit 4 and deploy-rs
      # rolled nymphadora back. A deploy never starts it now, and a run waits
      # for Prometheus to be ready.
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStartPre = "${pkgs.curl}/bin/curl -fsS -o /dev/null --retry 30 --retry-delay 2 --retry-all-errors ${cfg.prometheusUrl}/-/ready";
        ExecStart = "${pushScript} ${configFile}";
        DynamicUser = true;
        StateDirectory = "trmnl-homelab";
        # Secrets reach the script as systemd credentials: root reads the
        # agenix files, and the dynamic user reads its own copy only.
        LoadCredential = credentials;
        TimeoutStartSec = "3min";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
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

    systemd.timers.trmnl-homelab = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.onCalendar;
        # A small spread, so the push does not land on the same second as
        # every other quarter-hour job.
        RandomizedDelaySec = "30s";
        Persistent = true;
      };
    };
  };
}
