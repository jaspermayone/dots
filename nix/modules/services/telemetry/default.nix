# nix/modules/services/telemetry/default.nix
# Full telemetry stack: Grafana + Prometheus + InfluxDB v2 + Loki
# Grafana is exposed via Traefik and authenticates against an existing Authentik
# instance via Generic OAuth — no outpost or local Authentik needed.
{
  config,
  lib,
  pkgs,
  outputs,
  hostname,
  ...
}:

let
  cfg = config.atelier.services.telemetry;

  # atelier.probes from every NixOS host in the flake (../../system/probes).
  # This host's own list comes from `config`: reading it through `outputs`
  # would be infinite recursion. A host that fails to evaluate also stops
  # this one, which is the same rule `nix flake check` applies.
  fleetProbes =
    config.atelier.probes
    ++ lib.concatLists (
      lib.mapAttrsToList (name: host: lib.optionals (name != hostname) host.config.atelier.probes) (
        outputs.nixosConfigurations
      )
    );

  hasProbes = cfg.probes.targets != [ ];
  hasDnsProbes = cfg.dnsProbes.targets != [ ];
  hasPveExporter = cfg.pveExporter.envFile != null;

  # Relabel for the exporters that probe a target given as a URL parameter
  # (blackbox, pve): the target becomes `instance`, and the scrape goes to
  # the local exporter.
  probeRelabel = exporter: [
    {
      source_labels = [ "__address__" ];
      target_label = "__param_target";
    }
    {
      source_labels = [ "__param_target" ];
      target_label = "instance";
    }
    {
      target_label = "__address__";
      replacement = exporter;
    }
  ];

  # One provisioned Grafana alert rule on a Prometheus instant query: fire
  # when the value of `expr` for a series passes `op` `threshold`. Sends
  # straight to the email contact point, like the esports rule below.
  promRule =
    {
      uid,
      title,
      expr,
      op,
      threshold,
      for,
      groupBy,
      summary,
      description,
      noDataState ? "OK",
      labels ? { },
      # Set both for a rule on Loki: "loki-alerts" and "instant".
      datasourceUid ? "prometheus-alerts",
      queryType ? null,
    }:
    {
      inherit
        uid
        title
        for
        noDataState
        labels
        ;
      condition = "C";
      data = [
        {
          refId = "A";
          relativeTimeRange = {
            from = 600;
            to = 0;
          };
          inherit datasourceUid;
          model = {
            refId = "A";
            instant = true;
            inherit expr;
          }
          // lib.optionalAttrs (queryType != null) { inherit queryType; };
        }
        {
          refId = "B";
          datasourceUid = "__expr__";
          model = {
            refId = "B";
            type = "reduce";
            expression = "A";
            reducer = "last";
          };
        }
        {
          refId = "C";
          datasourceUid = "__expr__";
          model = {
            refId = "C";
            type = "threshold";
            expression = "B";
            conditions = [
              {
                evaluator = {
                  type = op;
                  params = [ threshold ];
                };
              }
            ];
          };
        }
      ];
      execErrState = "KeepLast";
      notification_settings = {
        receiver = "email";
        group_by = [ "alertname" ] ++ groupBy;
      };
      annotations = { inherit summary description; };
    };

  # Labels on a probe target. `instance` is the URL, so the alert can name it.
  probeLabels =
    t:
    {
      inherit (t) service env;
    }
    // t.labels;

  blackboxConfig = (pkgs.formats.yaml { }).generate "blackbox.yml" {
    modules = {
      http_2xx = {
        prober = "http";
        timeout = "10s";
        http = {
          preferred_ip_protocol = "ip4";
          follow_redirects = false;
        };
      };
      http_up = {
        prober = "http";
        timeout = "10s";
        http = {
          preferred_ip_protocol = "ip4";
          follow_redirects = false;
          valid_status_codes = [
            200
            204
            403
          ];
        };
      };
      # Does the resolver answer at all? SERVFAIL counts as an answer: when
      # the WAN is down, a working resolver cannot reach upstream, and that
      # is the WAN's fault, which the WAN state shows already.
      dns_answer = {
        prober = "dns";
        timeout = "5s";
        dns = {
          preferred_ip_protocol = "ip4";
          transport_protocol = "udp";
          query_name = "example.com";
          query_type = "A";
          valid_rcodes = [
            "NOERROR"
            "NXDOMAIN"
            "SERVFAIL"
          ];
        };
      };
    };
  };

  # The collector keeps Claude Code's data only, and strips the identity
  # attributes that Claude Code puts on every metric and event (user.email,
  # user.id, organization.id, host.id) before anything is stored: every
  # signed-in Grafana user can query Prometheus and Loki, and host.name says
  # which machine already. The deletes match by pattern, so an identity
  # attribute that a later Claude Code version adds (user.account_id, say) is
  # stripped too.
  otelConfig = (pkgs.formats.yaml { }).generate "otelcol.yaml" {
    receivers.otlp.protocols.http.endpoint = "0.0.0.0:${toString cfg.otelCollector.port}";
    processors = {
      memory_limiter = {
        check_interval = "5s";
        limit_mib = 256;
      };
      # settings.json puts the OTEL_* variables in the env of every command
      # Claude Code starts. A local app with an OpenTelemetry SDK would then
      # send its own logs and metrics here, with whatever request data they
      # hold. Drop everything whose service.name is not claude-code.
      "filter/claude-code" = {
        error_mode = "ignore";
        metrics.metric = [ ''resource.attributes["service.name"] != "claude-code"'' ];
        logs.log_record = [ ''resource.attributes["service.name"] != "claude-code"'' ];
        traces.span = [ ''resource.attributes["service.name"] != "claude-code"'' ];
      };
      "attributes/identity".actions =
        map
          (pattern: {
            inherit pattern;
            action = "delete";
          })
          [
            "^user\\..*"
            "^organization\\..*"
            ".*account.*"
            "^host\\.id$"
          ];
      # The resource processor deletes by key only, so the pattern delete of
      # resource attributes is a transform.
      # propagate: a statement that fails drops the batch, so identity data
      # is never stored because a delete did not run.
      "transform/identity" = {
        error_mode = "propagate";
        metric_statements = [
          {
            context = "resource";
            statements = [
              ''delete_matching_keys(attributes, "^(user|organization)\\..*")''
              ''delete_matching_keys(attributes, ".*account.*")''
              ''delete_key(attributes, "host.id")''
            ];
          }
        ];
        log_statements = [
          {
            context = "resource";
            statements = [
              ''delete_matching_keys(attributes, "^(user|organization)\\..*")''
              ''delete_matching_keys(attributes, ".*account.*")''
              ''delete_key(attributes, "host.id")''
            ];
          }
        ];
        # Spans carry the same identity attributes as the events. The
        # attributes processor above cleans span attributes only, so span
        # events are cleaned here.
        trace_statements = [
          {
            context = "resource";
            statements = [
              ''delete_matching_keys(attributes, "^(user|organization)\\..*")''
              ''delete_matching_keys(attributes, ".*account.*")''
              ''delete_key(attributes, "host.id")''
            ];
          }
          {
            context = "spanevent";
            statements = [
              ''delete_matching_keys(attributes, "^(user|organization)\\..*")''
              ''delete_matching_keys(attributes, ".*account.*")''
              ''delete_key(attributes, "host.id")''
            ];
          }
        ];
      };
      # Claude Code is told to send cumulative counters (settings.json). This
      # turns a client that still sends delta into cumulative, so a stray
      # delta sender does not write sawtooth counters.
      deltatocumulative = { };
      batch = { };
    };
    exporters = {
      prometheusremotewrite = {
        endpoint = "http://127.0.0.1:9090/api/v1/write";
        resource_to_telemetry_conversion.enabled = true;
      };
      "otlphttp/loki".endpoint = "http://127.0.0.1:3100/otlp";
    }
    // lib.optionalAttrs cfg.tempo.enable {
      "otlp/tempo" = {
        endpoint = "127.0.0.1:${toString cfg.tempo.otlpGrpcPort}";
        tls.insecure = true;
      };
    };
    service.pipelines = {
      metrics = {
        receivers = [ "otlp" ];
        processors = [
          "memory_limiter"
          "filter/claude-code"
          "attributes/identity"
          "transform/identity"
          "deltatocumulative"
          "batch"
        ];
        exporters = [ "prometheusremotewrite" ];
      };
      logs = {
        receivers = [ "otlp" ];
        processors = [
          "memory_limiter"
          "filter/claude-code"
          "attributes/identity"
          "transform/identity"
          "batch"
        ];
        exporters = [ "otlphttp/loki" ];
      };
    }
    // lib.optionalAttrs cfg.tempo.enable {
      traces = {
        receivers = [ "otlp" ];
        processors = [
          "memory_limiter"
          "filter/claude-code"
          "attributes/identity"
          "transform/identity"
          "batch"
        ];
        exporters = [ "otlp/tempo" ];
      };
    };
  };

  textfileDir = "/var/lib/prometheus-node-exporter-text";
in
{
  options.atelier.services.telemetry = {
    enable = lib.mkEnableOption "telemetry stack (Grafana, Prometheus, InfluxDB v2, Loki)";

    hostname = lib.mkOption {
      type = lib.types.str;
      example = "telemetry.hogwarts.dev";
      description = "Public hostname for the Grafana dashboard.";
    };

    authentikHostname = lib.mkOption {
      type = lib.types.str;
      default = "a.hogwarts.dev";
      description = "Hostname of the Authentik instance used for OAuth.";
    };

    grafanaAdminPasswordFile = lib.mkOption {
      type = lib.types.path;
      description = "File containing the Grafana admin password (single line, no newline).";
    };

    grafanaSecretKeyFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        File containing Grafana's secret key (single line, no newline).

        Grafana encrypts the secrets in its own database with this key. NixOS
        26.05 removed the built-in default, so it must now be given. Keep the
        old default value here rather than a fresh one: a new key makes every
        secret already in the database unreadable, and Grafana offers no
        supported way to rotate it.
      '';
    };

    grafanaOAuthEnvFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        Env file for Grafana OAuth secrets. Must contain:
          GF_AUTH_GENERIC_OAUTH_CLIENT_ID=<id>
          GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET=<secret>
      '';
    };

    influxdbDatabases = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "unifi"
        "telegraf"
      ];
      description = "InfluxDB 1.x databases to create on first boot.";
    };

    alerting = {
      emailTo = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "me@example.com";
        description = ''
          Where Grafana emails its alerts. Null leaves SMTP, the contact point
          and the alert rules out.
        '';
      };

      smtpEnvFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Env file with the SMTP password, never written to the store. Must
          contain:
            GF_SMTP_PASSWORD=<app password>
        '';
      };

      smtpHost = lib.mkOption {
        type = lib.types.str;
        default = "smtp.gmail.com:587";
      };

      smtpUser = lib.mkOption {
        type = lib.types.str;
        example = "alerts@gmail.com";
        description = "SMTP login. For Gmail, the primary address of the account.";
      };

      fromAddress = lib.mkOption {
        type = lib.types.str;
        example = "alerts@gmail.com";
        description = "The From address. Gmail rewrites it to the login unless it is an alias of that account.";
      };

      ntfy = {
        url = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "https://ntfy.example.com/alerts?template=grafana";
          description = ''
            ntfy topic URL that gets a push copy of every alert email. The
            `template=grafana` query makes ntfy format Grafana's webhook JSON.
            Null sends email only.
          '';
        };

        envFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = ''
            Env file with the ntfy access token, never written to the store.
            Must contain:
              GRAFANA_NTFY_TOKEN=tk_...
          '';
        };
      };
    };

    # ONE read-only MariaDB account on quibbler, serving several databases.
    #
    #   dnslogs           the Technitium query log, which the lab resolver pair
    #                     writes every DNS query to. Read by "DNS blocks".
    #                     The account is made by ansible/dns-report.yml (role
    #                     dns_report, dns_report_readers).
    #   executor_archive  the Executor Cloud tool call log, copied out daily by
    #                     the n8n workflow on floo, because Executor prunes at
    #                     30 days. Read by "Executor tool calls".
    #   gas               one row per car fill-up, written by the GAS n8n
    #                     workflow on floo when an Apple Shortcut POSTs to it.
    #
    # GRANT ON VIEWS, NEVER ON A BASE TABLE. Every signed-in Grafana user can
    # send any SQL to a datasource, so the account sees dnslogs.dns_volume and
    # dnslogs.dns_blocked but not dnslogs.dns_logs,
    # executor_archive.v_tool_calls but not executor_archive.executor_tool_calls
    # (whose `raw` column holds the full API object of every call), and
    # gas.v_fillups but not gas.fillups (whose `card`, `lat`, `lon` and `raw`
    # columns are the payment card and the exact coordinates of every stop).
    #
    # Was `dnsLogs` until the Executor archive arrived and made the name wrong.
    quibblerMysql = {
      passwordFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          File with the database password alone, readable by grafana. Null
          leaves every datasource below out, and the dashboards that name them
          show no data.
        '';
      };

      host = lib.mkOption {
        type = lib.types.str;
        # 10.100.20.55 before the renumber (2026-12-16). The grant on quibbler
        # names the client address (ansible dns_report_readers), so the
        # grafana@10.20.3.101 account must exist before this deploys.
        default = "10.20.3.55:3306";
        description = "MariaDB host and port (quibbler).";
      };

      user = lib.mkOption {
        type = lib.types.str;
        default = "grafana";
      };

      databases = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {
          dnslogs = "DNS logs";
          executor_archive = "Executor archive";
          gas = "Gas log";
        };
        description = ''
          Database name -> Grafana datasource display name. One datasource per
          entry.

          The uid is DERIVED from the database name, with underscores turned
          into hyphens: dnslogs -> "dnslogs", executor_archive ->
          "executor-archive". Dashboards name those uids, so renaming a key
          here breaks the dashboard that reads it. dashboards/dns-blocks.json
          names "dnslogs"; dashboards/executor-tool-calls.json names
          "executor-archive".
        '';
      };

      maxUserConnections = lib.mkOption {
        type = lib.types.int;
        default = 6;
        description = ''
          MAX_USER_CONNECTIONS on the account, as granted on quibbler. The
          connection pool of each datasource is this divided by the number of
          databases, so the datasources together never exceed the grant.
          MariaDB refuses the connection over the limit rather than queueing,
          which surfaces as a dashboard panel error. Raise the grant on
          quibbler before raising this.

          Adding the third database (gas) took each datasource from 3
          connections to 2, because the division floors. Two is enough for the
          panel counts today. If a panel starts failing to connect, raise
          MAX_USER_CONNECTIONS on grafana@10.100.20.101 to 10 first (a
          pool of 9, plus one for the TRMNL job), then raise this to 9; do
          not raise this one alone.

          The TRMNL homelab job (../trmnl-homelab) uses one more connection
          of the same account, outside this pool, for 12 s an hour. Grant
          one more than this value, or the job gets refused when every pool
          connection is open, and its DNS line shows n/a.
        '';
      };
    };

    # OTLP in, for clients that speak OpenTelemetry and not Prometheus or Loki:
    # Claude Code on the Macs (configs/claude/settings.json, env). Metrics go to
    # Prometheus through remote write, logs (Claude Code's events) to Loki's
    # OTLP endpoint. A collector, not Prometheus's own OTLP receiver, because
    # the NixOS Prometheus module has no `otlp` config section: without it the
    # resource attributes (host.name, service.version) land in target_info
    # only, and every panel needs a join.
    otelCollector = {
      enable = lib.mkEnableOption "OpenTelemetry Collector (OTLP/HTTP in, Prometheus and Loki out)";

      port = lib.mkOption {
        type = lib.types.port;
        default = 4318;
        description = "OTLP/HTTP port. Opened on tailscale0 only.";
      };
    };

    # Trace store for the collector's traces pipeline: Claude Code spans
    # (beta in Claude Code, CLAUDE_CODE_ENHANCED_TELEMETRY_BETA in
    # settings.json). Monolithic Tempo on local disk, loopback only: the
    # collector is the one way in, so its identity strip applies to spans too.
    tempo = {
      enable = lib.mkEnableOption "Grafana Tempo, the trace store behind the collector's traces pipeline";

      retention = lib.mkOption {
        type = lib.types.str;
        default = "336h";
        description = "How long Tempo keeps a trace (compactor block_retention).";
      };

      otlpGrpcPort = lib.mkOption {
        type = lib.types.port;
        default = 4317;
        description = "OTLP/gRPC port of Tempo's distributor, on 127.0.0.1.";
      };
    };

    # Black-box HTTP probes, and one alert when a probe fails. For services that
    # run somewhere this host cannot scrape, such as the Patchwork apps: their
    # public URL is the one path that needs no tailnet grant.
    probes = {
      targets = lib.mkOption {
        default = [ ];
        description = "URLs to probe every scrape interval. An empty list leaves the exporter out.";
        # The type is shared with atelier.probes, which every host can set.
        type = lib.types.listOf (import ../../system/probes/target-type.nix lib);
      };

      failFor = lib.mkOption {
        type = lib.types.str;
        default = "5m";
        description = "How long a production probe must fail before the alert fires. Rides out a deploy restart.";
      };

      stagingFailFor = lib.mkOption {
        type = lib.types.str;
        default = "30m";
        description = "The same for every env that is not production.";
      };
    };

    # DNS probes of the resolver pairs, for the TRMNL homelab status
    # (../trmnl-homelab). Job `blackbox_dns`, instance = the host name.
    dnsProbes.targets = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            host = lib.mkOption {
              type = lib.types.str;
              example = "marauders-map.hogwarts.internal";
            };
            tenant = lib.mkOption {
              type = lib.types.str;
              example = "hogwarts";
            };
          };
        }
      );
      default = [ ];
      description = "Resolvers to probe on port 53. An empty list leaves the job out.";
    };

    # More windows_exporter hosts in the `windows` job. The tenant DCs: each
    # one needs a firewall pinhole from this host (unifi/rules.py).
    extraWindowsTargets = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "peregrine.singlefeather.internal:9182" ];
    };

    # prometheus-pve-exporter on 127.0.0.1, job `pve`, for pve01 RAM, CPU and
    # uptime in Grafana and on the TRMNL screen. nixpkgs has the package and
    # no NixOS module, so the unit is here.
    pveExporter = {
      envFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Env file with PVE_USER, PVE_TOKEN_NAME, PVE_TOKEN_VALUE and
          PVE_VERIFY_SSL, for a read-only (PVEAuditor) API token. Null leaves
          the exporter out.
        '';
      };
      target = lib.mkOption {
        type = lib.types.str;
        default = "pve01.hogwarts.internal";
        description = "Proxmox API host that the exporter scrapes.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 9221;
      };
    };

    # OpenRouter usage, pulled from GET /api/v1/key every 5 minutes into the
    # node exporter's textfile collector. The free models of the
    # adversarial-review council use this account (1,000 free requests a day).
    openrouter.keyFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        File with an OpenRouter API key alone (sk-or-v1-...). An ordinary
        inference key, not a management key: /api/v1/key reports on the key
        that calls it. Null leaves the poller out.
      '';
    };

    extraScrapeConfigs = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      default = [ ];
      description = "More Prometheus scrape jobs, for exporters on other hosts.";
    };

    snmpExporter = {
      enable = lib.mkEnableOption "Prometheus SNMP exporter";

      port = lib.mkOption {
        type = lib.types.port;
        default = 9116;
      };

      community = lib.mkOption {
        type = lib.types.str;
        default = "public";
        description = "SNMPv2c community string used for all targets.";
      };

      targets = lib.mkOption {
        description = "SNMP devices to scrape. Targets are grouped by module into separate Prometheus jobs.";
        default = [ ];
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              address = lib.mkOption {
                type = lib.types.str;
                description = "IP address or hostname of the SNMP device.";
              };
              module = lib.mkOption {
                type = lib.types.enum [
                  "if_mib"
                  "apcups"
                  "printer_mib"
                ];
                default = "if_mib";
                description = "SNMP module to use (determines which OIDs are walked).";
              };
              labels = lib.mkOption {
                type = lib.types.attrsOf lib.types.str;
                default = { };
                description = "Extra Prometheus labels attached to this target's metrics.";
              };
            };
          }
        );
      };
    };
  };

  config = lib.mkIf cfg.enable {

    # Probes that the other hosts declare next to their routers.
    atelier.services.telemetry.probes.targets = fleetProbes;

    # ── Grafana ───────────────────────────────────────────────────────────────

    services.grafana = {
      enable = true;
      settings = {
        server = {
          http_addr = "0.0.0.0";
          http_port = 3000;
          domain = cfg.hostname;
          root_url = "https://${cfg.hostname}";
        };
        security = {
          admin_user = "admin";
          # $__file{} reads the secret at runtime without it landing in the store
          admin_password = "$__file{${cfg.grafanaAdminPasswordFile}}";
          disable_initial_admin_creation = false;
          secret_key = "$__file{${cfg.grafanaSecretKeyFile}}";
        };
        auth.disable_login_form = true;

        # The UniFi "UAP Insights" dashboard (imported from grafana.com, kept
        # in the Grafana database) has a clock panel. Grafana downloads it
        # into /var/lib/grafana/plugins at start, next to its own preinstalls.
        plugins.preinstall = "grafana-clock-panel";

        # The landing page for every user: dashboards/home.json (uid home).
        # A user or org preference set in the UI still wins over this.
        dashboards.default_home_dashboard_path = "${./dashboards}/home.json";

        # Only with alerting.emailTo. The password comes from GF_SMTP_PASSWORD
        # in alerting.smtpEnvFile.
        smtp = lib.mkIf (cfg.alerting.emailTo != null) {
          enabled = true;
          host = cfg.alerting.smtpHost;
          user = cfg.alerting.smtpUser;
          from_address = cfg.alerting.fromAddress;
          from_name = "Grafana";
          startTLS_policy = "MandatoryStartTLS";
        };

        "auth.generic_oauth" = {
          enabled = true;
          name = "Authentik";
          allow_sign_up = true;
          auto_login = true;
          scopes = "openid email profile groups";
          auth_url = "https://${cfg.authentikHostname}/application/o/authorize/";
          token_url = "https://${cfg.authentikHostname}/application/o/token/";
          api_url = "https://${cfg.authentikHostname}/application/o/userinfo/";
          use_pkce = true;
          # Map Authentik group membership to Grafana roles
          role_attribute_path = "contains(groups[*], 'grafana-admins') && 'Admin' || contains(groups[*], 'grafana-editors') && 'Editor' || contains(groups[*], 'grafana-viewers') && 'Viewer' || 'Viewer'";
        };
      };
      provision = {
        enable = true;
        dashboards.settings = {
          apiVersion = 1;
          providers = [
            {
              name = "telemetry";
              folder = "Infrastructure";
              folderUid = "infrastructure";
              type = "file";
              disableDeletion = true;
              updateIntervalSeconds = 30;
              options.path = ./dashboards;
            }
          ];
        };
        datasources.settings = {
          apiVersion = 1;
          datasources = [
            {
              name = "Prometheus";
              type = "prometheus";
              url = "http://localhost:9090";
              isDefault = true;
              jsonData.timeInterval = "15s";
            }
            # The same Prometheus again, with a fixed uid for the provisioned
            # alert rules and dashboards, as "Loki (alerts)" below.
            {
              name = "Prometheus (alerts)";
              type = "prometheus";
              uid = "prometheus-alerts";
              url = "http://localhost:9090";
              jsonData.timeInterval = "15s";
            }
            {
              name = "Loki";
              type = "loki";
              url = "http://localhost:3100";
            }
            # The same Loki again, with a fixed uid for the provisioned alert
            # rules. The first one keeps the random uid it has, so nothing
            # made in the UI against it breaks.
            {
              name = "Loki (alerts)";
              type = "loki";
              uid = "loki-alerts";
              url = "http://localhost:3100";
            }
          ]
          ++ lib.optionals cfg.tempo.enable [
            {
              name = "Tempo";
              type = "tempo";
              uid = "tempo";
              url = "http://127.0.0.1:3200";
            }
          ]
          ++ [
            {
              name = "InfluxDB";
              type = "influxdb";
              url = "http://localhost:8086";
              database = "unifi";
              jsonData.httpMode = "GET";
            }
          ]
          # One datasource per quibblerMysql.databases entry, all on the same
          # account. The uid is derived from the database name so that the
          # dashboards keep naming a stable value; see the option description.
          # The password is read from the file at start, so it is never in the
          # store.
          ++ lib.optionals (cfg.quibblerMysql.passwordFile != null) (
            lib.mapAttrsToList (database: displayName: {
              name = displayName;
              type = "mysql";
              uid = lib.replaceStrings [ "_" ] [ "-" ] database;
              url = cfg.quibblerMysql.host;
              user = cfg.quibblerMysql.user;
              jsonData = {
                inherit database;
                # Every schema holds UTC datetimes: dns_logs.timestamp,
                # executor_tool_calls.started_at, which the n8n workflow
                # converts from the API's ISO 8601 "Z" strings, and
                # fillups.filled_at, which the GAS workflow converts from the
                # Shortcut's local string and zone abbreviation. Without this
                # the session zone of the server decides what "last hour"
                # means, and every panel silently shifts by the offset.
                timezone = "+00:00";
                # Split the account's connection grant across the datasources
                # rather than letting each one open its own poolful. See
                # maxUserConnections.
                maxOpenConns =
                  cfg.quibblerMysql.maxUserConnections
                  / (lib.max 1 (builtins.length (builtins.attrNames cfg.quibblerMysql.databases)));
                maxIdleConns = 1;
                connMaxLifetime = 14400;
              };
              secureJsonData.password = "$__file{${cfg.quibblerMysql.passwordFile}}";
            }) cfg.quibblerMysql.databases
          );
        };
      };
    };

    assertions = [
      {
        assertion = cfg.alerting.emailTo == null || cfg.alerting.smtpEnvFile != null;
        message = "atelier.services.telemetry.alerting.emailTo needs alerting.smtpEnvFile, or Gmail refuses the login.";
      }
      {
        assertion = (cfg.alerting.ntfy.url == null) == (cfg.alerting.ntfy.envFile == null);
        message = "atelier.services.telemetry.alerting.ntfy needs both url and envFile: the topic refuses a post without the token.";
      }
      {
        assertion = cfg.alerting.ntfy.url == null || cfg.alerting.emailTo != null;
        message = "atelier.services.telemetry.alerting.ntfy needs alerting.emailTo: the ntfy push is a second integration on the \"email\" contact point.";
      }
      {
        assertion = cfg.tempo.enable -> cfg.otelCollector.enable;
        message = "atelier.services.telemetry.tempo needs otelCollector: the collector is Tempo's only way in.";
      }
    ];

    # The email alerts. One contact point and the rules below, which send to
    # it directly. The dxc esports lab stations write each player reset result to
    # the Windows Application log (source vmix-lab-reset, event 101 on a
    # failure). Alloy ships that log here as JSON lines through Loki. See
    # roles/reset_player in esports-ansible.
    services.grafana.provision.alerting = lib.mkIf (cfg.alerting.emailTo != null) {
      contactPoints.settings = {
        apiVersion = 1;
        contactPoints = [
          {
            orgId = 1;
            name = "email";
            receivers = [
              {
                uid = "email";
                type = "email";
                settings = {
                  addresses = cfg.alerting.emailTo;
                  singleEmail = true;
                };
              }
            ]
            # A second integration on the same contact point, so every rule
            # that sends to "email" also pushes to the phone. The token is
            # $GRAFANA_NTFY_TOKEN from alerting.ntfy.envFile: file
            # provisioning expands $NAME from the environment.
            ++ lib.optional (cfg.alerting.ntfy.url != null) {
              uid = "ntfy";
              type = "webhook";
              settings = {
                url = cfg.alerting.ntfy.url;
                httpMethod = "POST";
                authorization_scheme = "Bearer";
                authorization_credentials = "$GRAFANA_NTFY_TOKEN";
              };
            };
          }
        ];
      };
      rules.settings = {
        apiVersion = 1;
        groups = [
          {
            orgId = 1;
            name = "esports-lab";
            folder = "Infrastructure";
            interval = "1m";
            rules = [
              {
                uid = "esports-player-reset-failed";
                title = "Esports player reset failed";
                condition = "C";
                data = [
                  {
                    refId = "A";
                    relativeTimeRange = {
                      from = 900;
                      to = 0;
                    };
                    datasourceUid = "loki-alerts";
                    model = {
                      refId = "A";
                      queryType = "instant";
                      expr = ''sum by (host) (count_over_time({os="windows", channel="Application"} |= "vmix-lab-reset" |= "Player reset failed" [15m]))'';
                    };
                  }
                  {
                    refId = "B";
                    datasourceUid = "__expr__";
                    model = {
                      refId = "B";
                      type = "reduce";
                      expression = "A";
                      reducer = "last";
                    };
                  }
                  {
                    refId = "C";
                    datasourceUid = "__expr__";
                    model = {
                      refId = "C";
                      type = "threshold";
                      expression = "B";
                      conditions = [
                        {
                          evaluator = {
                            type = "gt";
                            params = [ 0 ];
                          };
                        }
                      ];
                    };
                  }
                ];
                # No failure lines is the normal state, not missing data. A
                # Loki restart keeps the last state, so it sends no email.
                noDataState = "OK";
                execErrState = "KeepLast";
                # Straight to the contact point. No policy tree is
                # provisioned, so the routes set in the UI stay as they are.
                notification_settings = {
                  receiver = "email";
                  group_by = [
                    "alertname"
                    "host"
                  ];
                };
                for = "0s";
                annotations = {
                  # index .Labels, not $labels: file provisioning expands
                  # $NAME from the environment.
                  summary = ''The player reset failed on {{ index .Labels "host" }}.'';
                  description = ''Read C:\ProgramData\vmix-lab\reset-player.log on {{ index .Labels "host" }}, or the Application log, source vmix-lab-reset, event 101. The reset stays owed, so the next sign-in tries again.'';
                };
                labels.lab = "esports";
              }
            ];
          }
        ]
        # The lab's Linux GPU machines. gpu-watch on each one sends JSON lines
        # through the lab's forwarder: kind="gpu" every 10 seconds,
        # kind="sensors" every minute, and kind="event" for a fault.
        ++ [
          {
            orgId = 1;
            name = "gpu-watch";
            folder = "Infrastructure";
            interval = "1m";
            rules =
              map
                (
                  rule:
                  promRule (
                    {
                      datasourceUid = "loki-alerts";
                      queryType = "instant";
                      op = "gt";
                      threshold = 0;
                      groupBy = [ "host" ];
                      labels.lab = "esports";
                    }
                    // rule
                  )
                )
                [
                  {
                    uid = "gpu-watch-fault";
                    # gpu-watch repeats a fault every 5 minutes while it lasts, so
                    # this stays on until the machine is fixed, and a fault that
                    # Loki got late still counts.
                    title = "GPU fault";
                    expr = ''sum by (host) (count_over_time({job="gpu-watch", kind="event"} | json | event=~"xid_79|gpu_lost|gpu_missing|no_readings" [15m]))'';
                    for = "0s";
                    summary = ''{{ index .Labels "host" }} lost a GPU, or its driver stopped answering.'';
                    description = ''It needs a power cycle. Before that, look at the minutes before the fault on the "GPU watch" dashboard, or in /var/log/gpu-watch on the machine.'';
                  }
                  # The card holds itself to 88 and slows down at 95. An average,
                  # so that one cooler reading doesn't end the alert.
                  {
                    uid = "gpu-watch-hot";
                    title = "GPU hot";
                    expr = ''avg_over_time({job="gpu-watch", kind="gpu"} | json | unwrap temp_c [10m]) by (host, gpu)'';
                    op = "gte";
                    threshold = 86;
                    for = "5m";
                    groupBy = [
                      "host"
                      "gpu"
                    ];
                    summary = ''GPU {{ index .Labels "gpu" }} of {{ index .Labels "host" }} averaged 86 °C or more for 10 minutes.'';
                    description = "Check its fans, dust and airflow.";
                  }
                  # Its last event says that it started, but nothing came in the
                  # last 10 minutes. gpu-watch sends "stop" at a normal shutdown,
                  # so a restart into Windows is quiet. 14 days: the machines
                  # restart every week, so a running one has a start in there.
                  {
                    uid = "gpu-watch-silent";
                    title = "GPU machine went silent";
                    expr = ''(last_over_time({job="gpu-watch", kind="event"} | json | event=~"start|stop" | label_format up=`{{ if eq .event "stop" }}0{{ else }}1{{ end }}` | unwrap up [14d]) by (host) == 1) unless sum by (host) (count_over_time({job="gpu-watch"}[10m]))'';
                    for = "5m";
                    summary = ''{{ index .Labels "host" }} stopped sending without a clean shutdown.'';
                    description = "It hung, lost power or lost its network. If every machine is silent, look at the forwarder first (10.64.0.170).";
                  }
                ];
          }
        ]
        ++ lib.optional hasProbes {
          orgId = 1;
          name = "service-probes";
          folder = "Infrastructure";
          interval = "1m";
          rules = [
            # Production: 5 minutes, which rides out a deploy restart.
            (promRule {
              uid = "service-probe-failed";
              title = "Service probe failed";
              expr = ''min by (service, env, instance) (probe_success{job="blackbox", env="production"})'';
              op = "lt";
              threshold = 1;
              for = cfg.probes.failFor;
              groupBy = [
                "service"
                "env"
              ];
              # The exporter or Prometheus is down: no probe ran, which is not
              # the same as every service being up.
              noDataState = "Alerting";
              labels.severity = "critical";
              summary = ''{{ index .Labels "service" }} (production) does not answer.'';
              description = ''{{ index .Labels "instance" }} failed every probe from nymphadora for ${cfg.probes.failFor}. Open the "Service probes" dashboard for the status code and timing.'';
            })
            # Staging is redeployed often and nobody depends on it at night, so
            # it waits longer and carries a lower severity.
            (promRule {
              uid = "service-probe-failed-staging";
              title = "Staging service probe failed";
              expr = ''min by (service, env, instance) (probe_success{job="blackbox", env!="production"})'';
              op = "lt";
              threshold = 1;
              for = cfg.probes.stagingFailFor;
              groupBy = [
                "service"
                "env"
              ];
              labels.severity = "warning";
              summary = ''{{ index .Labels "service" }} ({{ index .Labels "env" }}) does not answer.'';
              description = ''{{ index .Labels "instance" }} failed every probe from nymphadora for ${cfg.probes.stagingFailFor}. Open the "Service probes" dashboard for the status code and timing.'';
            })
          ];
        };
      };
    };

    # GF_AUTH_GENERIC_OAUTH_CLIENT_ID and GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET
    # come from the env file — never written to the store. GF_SMTP_PASSWORD
    # comes from alerting.smtpEnvFile the same way.
    systemd.services.grafana.serviceConfig.EnvironmentFile = [
      cfg.grafanaOAuthEnvFile
    ]
    ++ lib.optional (cfg.alerting.smtpEnvFile != null) cfg.alerting.smtpEnvFile
    ++ lib.optional (cfg.alerting.ntfy.envFile != null) cfg.alerting.ntfy.envFile;

    # ── Prometheus ────────────────────────────────────────────────────────────

    services.prometheus = {
      enable = true;
      listenAddress = "0.0.0.0";
      port = 9090;
      retentionTime = "30d";
      globalConfig.scrape_interval = "15s";
      # Accept pushed samples on /api/v1/write. The school lab pushes through
      # Grafana Alloy on esports-cache (dxc esports-ansible, lancache/), over
      # the tailnet, because nothing on the lab side is on long enough to be
      # scraped. The tailnet policy limits who can reach 9090.
      extraFlags = [ "--web.enable-remote-write-receiver" ];
      scrapeConfigs = [
        {
          job_name = "prometheus";
          static_configs = [ { targets = [ "localhost:9090" ]; } ];
        }
        {
          job_name = "node";
          static_configs = [ { targets = [ "localhost:9100" ]; } ];
        }
        {
          job_name = "unpoller";
          static_configs = [ { targets = [ "localhost:9130" ]; } ];
        }
        {
          job_name = "windows";
          static_configs = [
            {
              targets = [
                "prongs.hogwarts.internal:9182"
                "padfoot.hogwarts.internal:9182"
                "moony.hogwarts.internal:9182"
                "wormtail.hogwarts.internal:9182"
              ]
              ++ cfg.extraWindowsTargets;
            }
          ];
        }
      ]
      ++ lib.optional hasProbes {
        job_name = "blackbox";
        metrics_path = "/probe";
        static_configs = map (t: {
          targets = [ t.url ];
          labels = probeLabels t // {
            module = t.module;
          };
        }) cfg.probes.targets;
        relabel_configs = [
          {
            source_labels = [ "module" ];
            target_label = "__param_module";
          }
        ]
        ++ probeRelabel "127.0.0.1:9115";
      }
      ++ lib.optional hasDnsProbes {
        job_name = "blackbox_dns";
        metrics_path = "/probe";
        params.module = [ "dns_answer" ];
        static_configs = map (t: {
          targets = [ t.host ];
          labels = {
            inherit (t) tenant;
            service = "resolver";
          };
        }) cfg.dnsProbes.targets;
        relabel_configs = probeRelabel "127.0.0.1:9115";
      }
      ++ lib.optional hasPveExporter {
        job_name = "pve";
        metrics_path = "/pve";
        params = {
          module = [ "default" ];
          cluster = [ "1" ];
          node = [ "1" ];
        };
        static_configs = [ { targets = [ cfg.pveExporter.target ]; } ];
        relabel_configs = probeRelabel "127.0.0.1:${toString cfg.pveExporter.port}";
      }
      ++ cfg.extraScrapeConfigs
      ++ lib.optionals cfg.snmpExporter.enable (
        let
          targetsByModule = lib.groupBy (t: t.module) cfg.snmpExporter.targets;
        in
        lib.mapAttrsToList (module: targets: {
          job_name = "snmp_${module}";
          static_configs = map (
            t: { targets = [ t.address ]; } // lib.optionalAttrs (t.labels != { }) { labels = t.labels; }
          ) targets;
          metrics_path = "/snmp";
          params = {
            module = [ module ];
            auth = [ "public_v2" ];
          };
          relabel_configs = [
            {
              source_labels = [ "__address__" ];
              target_label = "__param_target";
            }
            {
              source_labels = [ "__param_target" ];
              target_label = "instance";
            }
            {
              target_label = "__address__";
              replacement = "127.0.0.1:${toString cfg.snmpExporter.port}";
            }
          ];
        }) targetsByModule
      );
    };

    services.prometheus.exporters.node = {
      enable = true;
      port = 9100;
      enabledCollectors = [
        "systemd"
        "processes"
        "textfile"
      ];
      # *.prom files that timers on this host write: openrouter.prom.
      extraFlags = [ "--collector.textfile.directory=${textfileDir}" ];
    };

    systemd.tmpfiles.rules = [ "d ${textfileDir} 0755 root root -" ];

    # ── Black-box probes ─────────────────────────────────────────────────────

    services.prometheus.exporters.blackbox = lib.mkIf (hasProbes || hasDnsProbes) {
      enable = true;
      listenAddress = "127.0.0.1";
      port = 9115;
      configFile = blackboxConfig;
    };

    # ── Proxmox exporter ─────────────────────────────────────────────────────

    systemd.services.prometheus-pve-exporter = lib.mkIf hasPveExporter {
      description = "Prometheus exporter for the Proxmox VE API";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        ExecStart = "${pkgs.prometheus-pve-exporter}/bin/pve_exporter --web.listen-address 127.0.0.1:${toString cfg.pveExporter.port}";
        # PVE_USER in the environment makes the exporter take its whole
        # config from the environment, so it needs no pve.yml.
        EnvironmentFile = cfg.pveExporter.envFile;
        DynamicUser = true;
        Restart = "on-failure";
        RestartSec = "10s";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };

    # ── OpenTelemetry Collector ──────────────────────────────────────────────

    services.opentelemetry-collector = lib.mkIf cfg.otelCollector.enable {
      enable = true;
      # contrib: prometheusremotewrite, deltatocumulative and the attributes
      # processors are not in the core distribution.
      package = pkgs.opentelemetry-collector-contrib;
      # A store path, so the module runs `otelcol validate` on it at build time.
      configFile = otelConfig;
    };

    # ── Tempo ────────────────────────────────────────────────────────────────

    services.tempo = lib.mkIf cfg.tempo.enable {
      enable = true;
      settings = {
        server = {
          http_listen_address = "127.0.0.1";
          http_listen_port = 3200;
          grpc_listen_address = "127.0.0.1";
          # Not the default 9095: Loki above sets no gRPC port, so it holds
          # *:9095 already, and Tempo would fail to bind and restart forever.
          grpc_listen_port = 9096;
        };
        distributor.receivers.otlp.protocols.grpc.endpoint = "127.0.0.1:${toString cfg.tempo.otlpGrpcPort}";
        compactor.compaction.block_retention = cfg.tempo.retention;
        storage.trace = {
          backend = "local";
          wal.path = "/var/lib/tempo/wal";
          local.path = "/var/lib/tempo/blocks";
        };
        usage_report.reporting_enabled = false;
      };
    };

    networking.firewall.interfaces.tailscale0.allowedTCPPorts = lib.mkIf cfg.otelCollector.enable [
      cfg.otelCollector.port
    ];

    # ── OpenRouter usage ─────────────────────────────────────────────────────
    # GET /api/v1/key answers with the usage and limits of the key that calls
    # it. Every numeric field of `data` becomes a gauge
    # openrouter_key_<field>, so a field that OpenRouter adds shows up without
    # a change here. A failed poll keeps the old file and sets
    # openrouter_poll_success 0, so a stale number does not look fresh.
    systemd.services.openrouter-usage = lib.mkIf (cfg.openrouter.keyFile != null) {
      description = "Poll OpenRouter key usage into the node exporter textfile collector";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [
        pkgs.curl
        pkgs.jq
      ];
      serviceConfig = {
        Type = "oneshot";
        # Root, because the textfile directory is root-owned. The key reaches
        # the script as a systemd credential, not through the agenix path.
        LoadCredential = "openrouter-key:${cfg.openrouter.keyFile}";
        ReadWritePaths = [ textfileDir ];
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
      script = ''
        set -euo pipefail
        out=${textfileDir}/openrouter.prom
        tmp=$(mktemp ${textfileDir}/.openrouter.XXXXXX)
        trap 'rm -f "$tmp"' EXIT
        now=$(date +%s)
        # The key goes to curl on stdin as a config line, not as an argument:
        # an argument is in /proc/<pid>/cmdline, which every local account on
        # this host can read. printf is a shell builtin, so it starts no
        # process that carries the key either.
        key=$(<"$CREDENTIALS_DIRECTORY/openrouter-key")
        # Every number in .data, nested ones too (rate_limit.requests becomes
        # openrouter_key_rate_limit_requests). jq fails on a body that is not
        # JSON or has no .data object, and that counts as a failed poll.
        if body=$(printf 'header = "Authorization: Bearer %s"\n' "$key" |
             curl -fsS --max-time 20 --config - https://openrouter.ai/api/v1/key) &&
           metrics=$(jq -er '.data | objects
             | [paths(numbers) as $p | {k: ($p | map(tostring) | join("_") | gsub("[^a-zA-Z0-9_]"; "_")), v: getpath($p)}]
             | unique_by(.k)
             | if length == 0 then error("no numbers") else .[] end
             | "openrouter_key_\(.k) \(.v)"' <<<"$body"); then
          {
            echo "# HELP openrouter_poll_success 1 when the last poll of /api/v1/key worked."
            echo "# TYPE openrouter_poll_success gauge"
            echo "openrouter_poll_success 1"
            echo "openrouter_poll_timestamp_seconds $now"
            echo "$metrics"
          } >"$tmp"
        else
          {
            echo "openrouter_poll_success 0"
            # Keep the last good numbers and their timestamp, so the dashboard
            # still has them and shows how old they are.
            grep -v -e '^openrouter_poll_success' -e '^#' "$out" 2>/dev/null || true
          } >"$tmp"
        fi
        chmod 0644 "$tmp"
        mv "$tmp" "$out"
        trap - EXIT
      '';
    };

    systemd.timers.openrouter-usage = lib.mkIf (cfg.openrouter.keyFile != null) {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "1m";
        OnUnitActiveSec = "5m";
      };
    };

    # ── InfluxDB 1.x ─────────────────────────────────────────────────────────
    # UniFi Poller requires InfluxDB 1.8.x; v2 is not supported.

    services.influxdb = {
      enable = true;
    };

    # Create configured databases on first boot — idempotent.
    systemd.services.influxdb-setup = {
      description = "InfluxDB 1.x database creation";
      after = [ "influxdb.service" ];
      requires = [ "influxdb.service" ];
      wantedBy = [ "multi-user.target" ];
      path = [
        pkgs.influxdb
        pkgs.curl
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = pkgs.writeShellScript "influxdb-setup" ''
          set -euo pipefail
          for i in $(seq 1 30); do
            curl -sf http://localhost:8086/ping && break
            sleep 1
          done
          ${lib.concatMapStringsSep "\n" (db: ''
            influx -execute "CREATE DATABASE ${db}" || true
          '') cfg.influxdbDatabases}
        '';
      };
    };

    # ── Loki ─────────────────────────────────────────────────────────────────

    services.loki = {
      enable = true;
      configuration = {
        auth_enabled = false;
        server.http_listen_port = 3100;
        common = {
          instance_addr = "127.0.0.1";
          path_prefix = "/var/lib/loki";
          storage.filesystem = {
            chunks_directory = "/var/lib/loki/chunks";
            rules_directory = "/var/lib/loki/rules";
          };
          replication_factor = 1;
          ring.kvstore.store = "inmemory";
        };
        schema_config.configs = [
          {
            from = "2020-10-24";
            store = "tsdb";
            object_store = "filesystem";
            schema = "v13";
            index = {
              prefix = "index_";
              period = "24h";
            };
          }
        ];
        limits_config = {
          reject_old_samples = true;
          reject_old_samples_max_age = "168h";
        };
        compactor = {
          working_directory = "/var/lib/loki/compactor";
          compaction_interval = "10m";
        };
      };
    };

    # ── SNMP exporter ─────────────────────────────────────────────────────────

    services.prometheus.exporters.snmp = lib.mkIf cfg.snmpExporter.enable {
      enable = true;
      port = cfg.snmpExporter.port;
      listenAddress = "127.0.0.1";
      configurationPath = pkgs.writeText "snmp.yml" ''
        # SNMPv2c auth — referenced by name in Prometheus scrape params
        auths:
          public_v2:
            community: ${cfg.snmpExporter.community}
            version: 2

        modules:
          # Standard interface stats — switches, routers, APs (IF-MIB / RFC 2863)
          if_mib:
            walk:
              - 1.3.6.1.2.1.2.2       # ifTable
              - 1.3.6.1.2.1.31.1.1    # ifXTable (64-bit counters)
            metrics:
              - name: ifAdminStatus
                oid: 1.3.6.1.2.1.2.2.1.7
                type: gauge
                help: "Desired state (1=up 2=down 3=testing)"
                indexes:
                  - labelname: ifIndex
                    type: gauge
                lookups:
                  - labels: [ifIndex]
                    labelname: ifDescr
                    oid: 1.3.6.1.2.1.2.2.1.2
                    type: DisplayString
              - name: ifOperStatus
                oid: 1.3.6.1.2.1.2.2.1.8
                type: gauge
                help: "Current state (1=up 2=down 3=testing 4=unknown 5=dormant 6=notPresent 7=lowerLayerDown)"
                indexes:
                  - labelname: ifIndex
                    type: gauge
                lookups:
                  - labels: [ifIndex]
                    labelname: ifDescr
                    oid: 1.3.6.1.2.1.2.2.1.2
                    type: DisplayString
              - name: ifSpeed
                oid: 1.3.6.1.2.1.2.2.1.5
                type: gauge
                help: Nominal bandwidth in bits/sec
                indexes:
                  - labelname: ifIndex
                    type: gauge
                lookups:
                  - labels: [ifIndex]
                    labelname: ifDescr
                    oid: 1.3.6.1.2.1.2.2.1.2
                    type: DisplayString
              - name: ifHCInOctets
                oid: 1.3.6.1.2.1.31.1.1.1.6
                type: counter
                help: Inbound bytes (64-bit counter)
                indexes:
                  - labelname: ifIndex
                    type: gauge
                lookups:
                  - labels: [ifIndex]
                    labelname: ifDescr
                    oid: 1.3.6.1.2.1.2.2.1.2
                    type: DisplayString
              - name: ifHCOutOctets
                oid: 1.3.6.1.2.1.31.1.1.1.10
                type: counter
                help: Outbound bytes (64-bit counter)
                indexes:
                  - labelname: ifIndex
                    type: gauge
                lookups:
                  - labels: [ifIndex]
                    labelname: ifDescr
                    oid: 1.3.6.1.2.1.2.2.1.2
                    type: DisplayString
              - name: ifInErrors
                oid: 1.3.6.1.2.1.2.2.1.14
                type: counter
                help: Inbound errored packets
                indexes:
                  - labelname: ifIndex
                    type: gauge
                lookups:
                  - labels: [ifIndex]
                    labelname: ifDescr
                    oid: 1.3.6.1.2.1.2.2.1.2
                    type: DisplayString
              - name: ifOutErrors
                oid: 1.3.6.1.2.1.2.2.1.20
                type: counter
                help: Outbound errored packets
                indexes:
                  - labelname: ifIndex
                    type: gauge
                lookups:
                  - labels: [ifIndex]
                    labelname: ifDescr
                    oid: 1.3.6.1.2.1.2.2.1.2
                    type: DisplayString

          # APC UPS monitoring (PowerNet-MIB)
          apcups:
            walk:
              - 1.3.6.1.4.1.318.1.1.1.2    # upsAdvBattery
              - 1.3.6.1.4.1.318.1.1.1.3    # upsAdvInput
              - 1.3.6.1.4.1.318.1.1.1.4    # upsAdvOutput
            metrics:
              - name: upsAdvBatteryCapacity
                oid: 1.3.6.1.4.1.318.1.1.1.2.2.1
                type: gauge
                help: Battery charge as percent of full capacity
              - name: upsAdvBatteryTemperature
                oid: 1.3.6.1.4.1.318.1.1.1.2.2.2
                type: gauge
                help: Battery temperature in Celsius
              - name: upsAdvBatteryRunTimeRemaining
                oid: 1.3.6.1.4.1.318.1.1.1.2.2.3
                type: gauge
                help: Remaining runtime in timeticks (divide by 100 for seconds)
              - name: upsAdvBatteryReplaceIndicator
                oid: 1.3.6.1.4.1.318.1.1.1.2.2.4
                type: gauge
                help: "Battery replacement needed (1=no 2=yes)"
              - name: upsAdvInputLineVoltage
                oid: 1.3.6.1.4.1.318.1.1.1.3.2.1
                type: gauge
                help: Input line voltage in VAC
              - name: upsAdvInputFrequency
                oid: 1.3.6.1.4.1.318.1.1.1.3.2.4
                type: gauge
                help: Input frequency in Hz
              - name: upsBasicOutputStatus
                oid: 1.3.6.1.4.1.318.1.1.1.4.1.1
                type: gauge
                help: "Output status (2=onLine 3=onBattery 7=off 8=rebooting)"
              - name: upsAdvOutputVoltage
                oid: 1.3.6.1.4.1.318.1.1.1.4.2.1
                type: gauge
                help: Output voltage in VAC
              - name: upsAdvOutputLoad
                oid: 1.3.6.1.4.1.318.1.1.1.4.2.3
                type: gauge
                help: Output load as percent of rated capacity

          # Generic printer monitoring (Printer-MIB / hrPrinter)
          printer_mib:
            walk:
              - 1.3.6.1.2.1.43.11.1.1    # prtMarkerSuppliesTable
              - 1.3.6.1.2.1.25.3.5.1     # hrPrinterTable
            metrics:
              - name: hrPrinterStatus
                oid: 1.3.6.1.2.1.25.3.5.1.1
                type: gauge
                help: "Printer status (3=idle 4=printing 5=warmup)"
                indexes:
                  - labelname: hrDeviceIndex
                    type: gauge
              - name: prtMarkerSuppliesMaxCapacity
                oid: 1.3.6.1.2.1.43.11.1.1.8
                type: gauge
                help: Maximum supply capacity (-1=unlimited)
                indexes:
                  - labelname: hrDeviceIndex
                    type: gauge
                  - labelname: prtMarkerSuppliesIndex
                    type: gauge
              - name: prtMarkerSuppliesLevel
                oid: 1.3.6.1.2.1.43.11.1.1.9
                type: gauge
                help: Current supply level (-2=full -3=ok; negative values indicate low/unknown)
                indexes:
                  - labelname: hrDeviceIndex
                    type: gauge
                  - labelname: prtMarkerSuppliesIndex
                    type: gauge
      '';
    };

    # ── Traefik conf.d ────────────────────────────────────────────────────────
    # Exposes Grafana at cfg.hostname. Grafana itself enforces authentication
    # via Authentik OAuth — no forwardAuth middleware needed here.
    # hsts is defined here as the shared global middleware for this host.
    environment.etc."traefik/conf.d/telemetry.toml" = {
      source = (pkgs.formats.toml { }).generate "telemetry.toml" {
        http = {
          middlewares.hsts.headers = {
            stsSeconds = 31536000;
            stsIncludeSubdomains = true;
            stsPreload = true;
          };
          routers.grafana = {
            rule = "Host(`${cfg.hostname}`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "grafana";
          };
          services.grafana.loadBalancer.servers = [
            { url = "http://127.0.0.1:3000"; }
          ];
        };
      };
    };

    # ── Firewall ──────────────────────────────────────────────────────────────
    # Prometheus, InfluxDB, and Loki listen on all interfaces so other machines
    # (e.g. over Tailscale) can scrape/push metrics and logs.
    # Port 9100 (node-exporter) stays on localhost — Prometheus scrapes it locally.
    networking.firewall.allowedTCPPorts = [
      9090 # Prometheus
      8086 # InfluxDB
      3100 # Loki
    ];
  };
}
