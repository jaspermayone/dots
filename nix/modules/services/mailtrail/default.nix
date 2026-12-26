# nix/modules/services/mailtrail/default.nix
# mailtrail indexer: a timer that parses newly archived email.
#
# The mailtrail Worker (singlefeather/mailtrail) stores each org's mail in R2
# and indexes only the headers in D1, to stay inside the Workers Free CPU
# limit. This timer runs `mailtrail-index <org>` for each org: it reads each
# new raw message from R2 and writes its body text, snippet and attachment
# list back to D1. Running it twice is safe.
#
#   Gmail ─copy─> Worker ─> R2 + D1 (headers) <─ mailtrail-index (this timer)
#
# environmentFile holds CLOUDFLARE_API_TOKEN: one user API token with D1 Edit
# and Workers R2 Storage Read on every org's account. With the token set, the
# indexer sends its SQL (which holds email text) to the D1 API in a request
# body, never as a process argument that other users on the host could read.
#
# The unit fails when any message fails or the token stops working. Nothing
# alerts on that yet: check `systemctl status mailtrail-index`.
{
  config,
  lib,
  ...
}:

let
  cfg = config.atelier.services.mailtrail;
in
{
  options.atelier.services.mailtrail = {
    enable = lib.mkEnableOption "the mailtrail indexer timer";

    package = lib.mkOption {
      type = lib.types.package;
      description = "The mailtrail CLI package (packages.<system>.default of singlefeather/mailtrail).";
    };

    orgs = lib.mkOption {
      type = lib.types.listOf (
        lib.types.enum [
          "singlefeather"
          "patchwork"
        ]
      );
      default = [
        "singlefeather"
        "patchwork"
      ];
      description = "The orgs to index. Each one must be deployed first.";
    };

    environmentFile = lib.mkOption {
      type = lib.types.path;
      description = "Env file with CLOUDFLARE_API_TOKEN.";
    };

    onCalendar = lib.mkOption {
      type = lib.types.str;
      default = "*:0/15";
      description = "When the indexer runs.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.orgs != [ ];
        message = "atelier.services.mailtrail.orgs is empty: the timer would index nothing and still succeed.";
      }
    ];

    users.users.mailtrail = {
      isSystemUser = true;
      group = "mailtrail";
      home = "/var/lib/mailtrail";
    };
    users.groups.mailtrail = { };

    systemd.services.mailtrail-index = {
      description = "mailtrail: index new archived email";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      # One org that fails does not stop the others; the unit still fails.
      script = ''
        rc=0
        for org in ${lib.escapeShellArgs cfg.orgs}; do
          ${cfg.package}/bin/mailtrail-index "$org" || rc=1
        done
        exit $rc
      '';
      environment = {
        # wrangler writes its config and logs under HOME.
        HOME = "/var/lib/mailtrail";
        WRANGLER_SEND_METRICS = "false";
      };
      serviceConfig = {
        Type = "oneshot";
        User = "mailtrail";
        Group = "mailtrail";
        EnvironmentFile = cfg.environmentFile;
        StateDirectory = "mailtrail";
        StateDirectoryMode = "0700";
        # A backlog resumes at the next run.
        TimeoutStartSec = "1h";
        UMask = "0077";
        # alastor sits in swap: a huge message must not push it over.
        MemoryHigh = "512M";
        MemoryMax = "1G";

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
        CapabilityBoundingSet = "";
        LockPersonality = true;
        ProtectClock = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
      };
    };

    systemd.timers.mailtrail-index = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.onCalendar;
        Persistent = true;
        RandomizedDelaySec = "1min";
      };
    };
  };
}
