# nix/modules/services/dmarc/default.nix
# DMARC aggregate report monitoring.
#
# Every zone's rua points at a dmarc_reports@ alias on one of two Google
# Groups (singlefeather.com and patchworklabs.org). A Gmail account that is a
# member of both groups gets a copy of each report. dmarc.py reads that account
# over IMAP (read-only), stores the reports in Postgres, and mails a weekly
# digest and a daily alert for new failing sources. Grafana shows the "DMARC"
# dashboard.
#
#   receivers ─rua─> Google Groups ─> Gmail (account) ─IMAP─> dmarc-fetch ─> Postgres <─ Grafana
#                                                                             │
#                                         dmarc-digest (Mon), dmarc-alert ─SMTP─> mailTo
#
# Earlier reports that went to the groups before the account joined do not
# reach the mailbox. Import them by hand: sudo -u dmarc dmarc import <files>.
# Imported reports fill the dashboard and the digest. The alert ignores report
# periods older than 3 days, so an import does not set it off.
#
# Needs the telemetry module on the same host, for Grafana.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.atelier.services.dmarc;

  python = pkgs.python3.withPackages (ps: [ ps.psycopg ]);

  # The unit tests run at build time, so a broken parser fails the deploy
  # before it reaches the host.
  script = pkgs.runCommand "dmarc-script" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    cp ${./dmarc.py} dmarc.py
    cp ${./test_dmarc.py} test_dmarc.py
    python3 -m unittest -q test_dmarc
    install -Dm444 ${./dmarc.py} $out/dmarc.py
  '';

  # `dmarc import ...` and `dmarc digest --dry-run` for a person on the host:
  # sudo -u dmarc dmarc digest --dry-run
  cli = pkgs.writeShellScriptBin "dmarc" ''
    export DMARC_DSN="dbname=dmarc host=/run/postgresql"
    exec ${python}/bin/python3 ${script}/dmarc.py "$@"
  '';

  mkJob = name: args: {
    description = "DMARC reports: ${name}";
    after = [
      "network-online.target"
      "postgresql.target"
    ];
    requires = [ "postgresql.target" ];
    wants = [ "network-online.target" ];
    environment = {
      DMARC_DSN = "dbname=dmarc host=/run/postgresql";
      DMARC_IMAP_USER = cfg.account;
      DMARC_PASSWORD_VAR = cfg.passwordVariable;
      DMARC_IMAP_FOLDER = cfg.imapFolder;
      DMARC_QUERY = cfg.query;
      DMARC_MAIL_TO = cfg.mailTo;
    };
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${python}/bin/python3 ${script}/dmarc.py ${args}";
      # systemd reads the file as root, so the grafana owner on the agenix
      # secret does not stop it.
      EnvironmentFile = cfg.passwordEnvFile;
      User = "dmarc";
      Group = "dmarc";
      TimeoutStartSec = "30min";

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

  mkTimer = onCalendar: {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = onCalendar;
      Persistent = true;
      RandomizedDelaySec = "2min";
    };
  };
in
{
  options.atelier.services.dmarc = {
    enable = lib.mkEnableOption "DMARC report monitoring (Gmail fetch, Postgres, Grafana dashboard, mail digest)";

    account = lib.mkOption {
      type = lib.types.str;
      example = "reports@gmail.com";
      description = ''
        Gmail account that is a member of the dmarc_reports groups. dmarc.py
        reads its mail over IMAP and sends the digest and alerts from it.
      '';
    };

    passwordEnvFile = lib.mkOption {
      type = lib.types.path;
      description = "Env file that holds the account's Google app password, in passwordVariable.";
    };

    passwordVariable = lib.mkOption {
      type = lib.types.str;
      default = "GF_SMTP_PASSWORD";
      description = ''
        Variable in passwordEnvFile that holds the app password. The default
        matches the Grafana SMTP env file, so one secret serves both.
      '';
    };

    imapFolder = lib.mkOption {
      type = lib.types.str;
      default = "[Gmail]/All Mail";
      description = "IMAP folder to search. All Mail finds reports that a filter archived or labelled.";
    };

    query = lib.mkOption {
      type = lib.types.str;
      default = "list:dmarc_reports.singlefeather.com OR list:dmarc_reports.patchworklabs.org";
      description = ''
        Gmail search (X-GM-RAW) that finds report mail. Google Groups set
        List-Id to <group.domain>, which list: matches.
      '';
    };

    mailTo = lib.mkOption {
      type = lib.types.str;
      description = "Where the weekly digest and the alerts go.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.postgresql = {
      enable = true;
      ensureDatabases = [ "dmarc" ];
      ensureUsers = [
        {
          name = "dmarc";
          ensureDBOwnership = true;
        }
        # Grafana connects over the socket with peer auth. dmarc.py grants it
        # SELECT on the report tables.
        { name = "grafana"; }
      ];
    };

    users.users.dmarc = {
      isSystemUser = true;
      group = "dmarc";
    };
    users.groups.dmarc = { };

    environment.systemPackages = [ cli ];

    systemd.services.dmarc-fetch = mkJob "fetch" "fetch";
    systemd.timers.dmarc-fetch = mkTimer "*:0/30";

    # Monday morning, host time (America/New_York): the week's summary and
    # the p=reject check per domain.
    systemd.services.dmarc-digest = mkJob "weekly digest" "digest";
    # Off the :00 and :30 marks of the fetch timer, so the jobs rarely overlap.
    systemd.timers.dmarc-digest = mkTimer "Mon *-*-* 07:10:00";

    # Mails only when a source that sent nothing for a domain in 30 days
    # starts to fail DMARC for it.
    systemd.services.dmarc-alert = mkJob "new failure alert" "alert";
    systemd.timers.dmarc-alert = mkTimer "*-*-* 07:40:00";

    services.grafana.provision = {
      datasources.settings.datasources = [
        {
          name = "DMARC";
          uid = "dmarc";
          type = "grafana-postgresql-datasource";
          # A path means a unix socket. Peer auth maps the grafana unix user
          # to the grafana role, so no password exists to leak.
          url = "/run/postgresql";
          user = "grafana";
          jsonData = {
            database = "dmarc";
            sslmode = "disable";
            postgresVersion = 1700;
          };
        }
      ];
      dashboards.settings.providers = [
        {
          name = "dmarc";
          folder = "Email";
          folderUid = "email";
          type = "file";
          disableDeletion = true;
          updateIntervalSeconds = 30;
          options.path = ./dashboards;
        }
      ];
    };
  };
}
