{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  # The dorm UCG Fiber (504 Suite). Same ID as CONSOLE in unifi/sites/dorm.py.
  dormConsole = "A89C6C984B900000000009CCEDB6000000000A58756500000000696C51AA:1670234867";

  openrouterKeyFile = ../../../secrets/openrouter-usage-key.age;
  hasOpenrouterKey = builtins.pathExists openrouterKeyFile;

  # TRMNL homelab status (../../modules/services/trmnl-homelab). Each secret
  # is wired only once its file exists and git tracks it, like the OpenRouter
  # key: the webhook URL turns the push on, the other two fill their parts
  # of the screen. The warnings below name each missing one.
  trmnlWebhookFile = ../../../secrets/trmnl-homelab-webhook.age;
  hasTrmnlWebhook = builtins.pathExists trmnlWebhookFile;
  pveEnvFile = ../../../secrets/pve-exporter-env.age;
  hasPveEnv = builtins.pathExists pveEnvFile;
  truenasKeyFile = ../../../secrets/truenas-readonly-key.age;
  hasTruenasKey = builtins.pathExists truenasKeyFile;

  # exportarr (onedr0p/exportarr) for the *arr apps on pensieve, which run as
  # TrueNAS apps. port is the exporter on nymphadora (loopback only, the
  # upstream default per app), appPort the app's node port on pensieve (see
  # the arr.toml routes in ../alastor/configuration.nix). The apps use
  # AuthenticationMethod External, but their API still needs the X-Api-Key,
  # so each exporter gets its app's key: Settings > General > API Key.
  # A missing or untracked key file turns that one exporter off; the
  # warning below names it. nymphadora and pensieve share the Servers VLAN,
  # so no gateway rule is needed.
  arrApps = {
    sonarr = {
      port = 9707;
      appPort = 30113;
    };
    radarr = {
      port = 9708;
      appPort = 30025;
    };
    prowlarr = {
      port = 9710;
      appPort = 30050;
    };
  };
  arrKeyFile = app: ../../../secrets/exportarr-${app}-key.age;
  arrWithKey = lib.filterAttrs (app: _: builtins.pathExists (arrKeyFile app)) arrApps;
  arrMissingKey = lib.attrNames (lib.removeAttrs arrApps (lib.attrNames arrWithKey));

  # One tile per tenant on the TRMNL screen. Names, not addresses: the lab
  # renumber to 10.VLAN.SITE is planned. pve01, merlin and hobby got their
  # DNS records on 2026-12-12, and talon (10.70.3.20) on 2026-12-17. A
  # target that never answered in 30 days shows n/a on the screen, not red,
  # so it stays n/a until it works.
  homelabTenants = [
    {
      name = "hogwarts";
      dcs = [
        "prongs.hogwarts.internal"
        "padfoot.hogwarts.internal"
      ];
      resolvers = [
        "marauders-map.hogwarts.internal"
        "remembrall.hogwarts.internal"
      ];
    }
    {
      name = "singlefeather";
      dcs = [
        "peregrine.singlefeather.internal"
        "gyrfalcon.singlefeather.internal"
      ];
      resolvers = [
        "merlin.singlefeather.internal"
        "hobby.singlefeather.internal"
      ];
    }
    {
      name = "patchwork";
      dcs = [
        "loom.patchwork.internal"
        "spindle.patchwork.internal"
      ];
      # Patchwork has no resolver pair: sampler and swatch were retired on
      # 2026-10-12 (patchworklabsorg/infra ad/org.json retiredHosts), and
      # patchwork hosts use loom and spindle for DNS (modules/common
      # lanNameservers). So the DCs are the resolvers here.
      resolvers = [
        "loom.patchwork.internal"
        "spindle.patchwork.internal"
      ];
    }
  ];
  # The hogwarts DCs are in the `windows` job already.
  tenantDcs = lib.concatMap (t: t.dcs) (lib.filter (t: t.name != "hogwarts") homelabTenants);

  # Public health URLs of Weave and the Patchwork apps (patchworklabsorg/infra).
  # Probed through Cloudflare and Traefik like any user, because nymphadora
  # has no tailnet grant to tag:patchwork, and should not get one. Health
  # paths: Rails /up (modules/{quilt,stash}, hosts/twill), Krater /healthz and
  # /healthz/worker (hosts/weft/krater.nix). Krater's S3 gateways have no
  # health path and answer 403 at /, so they use http_up.
  patchwork = env: service: path: {
    inherit service env;
    url = "https://${service}${
      lib.optionalString (env == "staging") "-staging"
    }.patchworklabs.org${path}";
    labels.org = "patchwork";
  };
  patchworkProbes =
    lib.concatMap
      (env: [
        (patchwork env "weave" "/up")
        (patchwork env "quilt" "/up")
        (patchwork env "krater" "/healthz")
        (
          patchwork env "krater" "/healthz/worker"
          // {
            service = "krater-worker";
          }
        )
        (
          patchwork env "krater" "/"
          // {
            service = "krater-storage";
            url = "https://krater${
              lib.optionalString (env == "staging") "-staging"
            }-storage.patchworklabs.org/";
            module = "http_up";
          }
        )
        (patchwork env "stash" "/up")
        # Selvage (twill) is not deployed yet, so its probe only fired
        # alerts. Add `(patchwork env "selvage" "/up")` back when
        # selvage{,-staging}.patchworklabs.org/up answers.
      ])
      [
        "production"
        "staging"
      ];

  # One UnPoller container as a systemd service. See "UniFi Poller" below.
  mkUnpoller =
    {
      name,
      description,
      args,
      envFile ? null,
      secrets ? [ ],
    }:
    {
      inherit description;
      # The container reads its secrets once, at start. Restart it when one
      # changes, or a rotated key stays in use until the next reboot.
      restartTriggers = map (s: s.file) secrets;
      after = [
        "docker.service"
        "influxdb.service"
        "network-online.target"
      ];
      requires = [
        "docker.service"
        "influxdb.service"
      ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStartPre = [
          "-${pkgs.docker}/bin/docker stop ${name}"
          "-${pkgs.docker}/bin/docker rm ${name}"
          "-${pkgs.docker}/bin/docker pull ghcr.io/unpoller/unpoller:latest"
        ];
        ExecStart = lib.concatStringsSep " " (
          [ "${pkgs.docker}/bin/docker run --name ${name} --network=host" ]
          ++ lib.optional (envFile != null) "--env-file ${envFile}"
          ++ [
            "-e UP_INFLUXDB_URL=http://localhost:8086 -e UP_INFLUXDB_DB=unifi"
            "-e UP_POLLER_DEBUG=false"
          ]
          ++ args
          ++ [ "ghcr.io/unpoller/unpoller:latest" ]
        );
        ExecStop = "${pkgs.docker}/bin/docker stop ${name}";
        Restart = "on-failure";
        RestartSec = "10s";
        StandardOutput = "journal";
        StandardError = "journal";
        SyslogIdentifier = name;
      };
    };
in
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/system/lab-ula
    ./disk-config.nix
    ../../modules/system/age-identity
    ../../modules/services/traefik
    ../../modules/services/telemetry
    ../../modules/services/techspot-kiosk
    ../../modules/services/dmarc
    ../../modules/services/trmnl-homelab
  ];

  # The lab IPv6 ULA (docs/designs/ipv6.md in jaspermayone/infra).
  atelier.labUla = {
    enable = true;
    ipv4 = "10.20.3.101";
  };

  networking = {
    hostName = "nymphadora";
    useDHCP = false;
    interfaces.ens18.useDHCP = true;
    dhcpcd.wait = "background";
    dhcpcd.extraConfig = ''
      nooption domain_name_servers, domain_search
      clientid
    '';
    nameservers = [ "10.20.3.10" ];
    search = [ "hogwarts.internal" ];
  };

  time.timeZone = "America/New_York";

  warnings =
    lib.optional (!hasOpenrouterKey)
      "nymphadora: secrets/openrouter-usage-key.age is missing or not tracked by git, so the OpenRouter usage poller is off."
    ++
      lib.optional (!hasTrmnlWebhook)
        "nymphadora: secrets/trmnl-homelab-webhook.age is missing or not tracked by git, so the TRMNL homelab push is off."
    ++
      lib.optional (!hasPveEnv)
        "nymphadora: secrets/pve-exporter-env.age is missing or not tracked by git, so the pve exporter is off and the TRMNL pools and backups show n/a."
    ++
      lib.optional (!hasTruenasKey)
        "nymphadora: secrets/truenas-readonly-key.age is missing or not tracked by git, so the TRMNL screen has no NAS pools."
    ++ map (
      app:
      "nymphadora: secrets/exportarr-${app}-key.age is missing or not tracked by git, so the ${app} exporter is off."
    ) arrMissingKey;

  boot.loader.grub.enable = true;

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "no";
      AuthorizedKeysCommand = "/run/current-system/sw/bin/sss_ssh_authorizedkeys %u | sed 's/^SSHKey://'";
      AuthorizedKeysCommandUser = "root";
    };
  };

  users.users.jsp = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "docker"
    ];
    shell = pkgs.zsh;
    openssh.authorizedKeys.keys = import ../jsp-authorized-keys.nix;
  };

  nixpkgs.config.allowUnfree = true;

  programs.zsh.enable = true;

  security.sudo.wheelNeedsPassword = false;

  # ── agenix secrets ───────────────────────────────────────────────────────────
  # After installing: get the host public key with `ssh-keyscan nymphadora`,
  # add it to secrets/secrets.nix, then re-encrypt / create the secrets below.
  # Post-quantum age identity, made on first activation (see
  # ../../modules/system/age-identity). The module sets age.identityPaths: the
  # PQ key, plus the SSH ed25519 host key until every secret has post-quantum
  # recipients only (castle.ageIdentity.keepSshIdentities).
  castle.ageIdentity.enable = true;

  age.secrets = {
    cloudflare-credentials = {
      file = ../../../secrets/cloudflare-credentials.age;
    };
    grafana-admin-password = {
      file = ../../../secrets/grafana-admin-password.age;
      owner = "grafana";
    };
    grafana-oauth-env = {
      file = ../../../secrets/grafana-oauth-env.age;
      owner = "grafana";
    };
    # The key that Grafana uses to encrypt the secrets in its own database.
    # It holds the old built-in default, which NixOS 26.05 removed. A new key
    # makes the secrets already in the database unreadable.
    grafana-secret-key = {
      file = ../../../secrets/grafana-secret-key.age;
      owner = "grafana";
    };
    # GF_SMTP_PASSWORD=<Google app password>, for the Grafana email alerts.
    grafana-smtp-env = {
      file = ../../../secrets/grafana-smtp-env.age;
      owner = "grafana";
    };
    # GRAFANA_NTFY_TOKEN=tk_..., the token of the `grafana` user on
    # ntfy.hogwarts.dev (write-only on the `alerts` topic).
    grafana-ntfy-env = {
      file = ../../../secrets/grafana-ntfy-env.age;
      owner = "grafana";
    };
    # Password of grafana@10.100.20.101 on quibbler's MariaDB, read-only on a
    # view per database: the DNS query log and the Executor tool call archive.
    # The password alone, for $__file. The file name still says dnslogs
    # because ansible/roles/dns_report creates the account and the Ansible
    # vault key is vault_dns_report_grafana_db_password; the three names are
    # kept in step on purpose.
    grafana-dnslogs-password = {
      file = ../../../secrets/grafana-dnslogs-password.age;
      owner = "grafana";
    };
    unpoller-env = {
      file = ../../../secrets/unpoller-env.age;
    };
    # Site Manager API key, only for UnPoller, to poll the dorm console.
    unpoller-dorm-key = {
      file = ../../../secrets/unpoller-dorm-key.age;
    };
    # Bearer token for the TechSpot kiosk sync flow. The same value lives in
    # the flow; flows/telemetry-sync/create-flow.py in the kiosk repo puts it
    # there.
    techspot-kiosk-token = {
      file = ../../../secrets/techspot-kiosk-token.age;
    };
  }
  # OpenRouter API key (the key alone) for the usage poller of the telemetry
  # module. Wired only once the file exists, so the host builds before the
  # key is made: `cd secrets && agenix -e openrouter-usage-key.age ...`, then
  # `git add` it. The flake sees tracked files only, so an untracked key file
  # leaves the poller out (the warning below says so).
  // lib.optionalAttrs hasOpenrouterKey {
    openrouter-usage-key.file = openrouterKeyFile;
  }
  // lib.optionalAttrs hasTrmnlWebhook {
    trmnl-homelab-webhook.file = trmnlWebhookFile;
  }
  // lib.optionalAttrs hasPveEnv {
    pve-exporter-env.file = pveEnvFile;
  }
  // lib.optionalAttrs hasTruenasKey {
    truenas-readonly-key.file = truenasKeyFile;
  }
  // lib.mapAttrs' (
    app: _: lib.nameValuePair "exportarr-${app}-key" { file = arrKeyFile app; }
  ) arrWithKey;

  services.prometheus.exporters = lib.mapAttrs' (
    app: a:
    lib.nameValuePair "exportarr-${app}" {
      enable = true;
      inherit (a) port;
      # The nixpkgs module does not pass listenAddress to exportarr, which
      # reads INTERFACE (default 0.0.0.0). Keep both, so a module fix changes
      # nothing.
      listenAddress = "127.0.0.1";
      environment.INTERFACE = "127.0.0.1";
      url = "http://pensieve.hogwarts.internal:${toString a.appPort}";
      apiKeyFile = config.age.secrets."exportarr-${app}-key".path;
    }
  ) arrWithKey;

  # ── Traefik ───────────────────────────────────────────────────────────────────
  services.traefik-compose = {
    enable = true;
    acmeEmail = "jaspermayone@gmail.com";
    cloudflareCredentialsFile = config.age.secrets.cloudflare-credentials.path;
  };

  # ── Telemetry stack ───────────────────────────────────────────────────────────
  atelier.services.telemetry = {
    enable = true;
    hostname = "telemetry.hogwarts.dev";
    authentikHostname = "a.hogwarts.dev";
    grafanaAdminPasswordFile = config.age.secrets.grafana-admin-password.path;
    grafanaOAuthEnvFile = config.age.secrets.grafana-oauth-env.path;
    grafanaSecretKeyFile = config.age.secrets.grafana-secret-key.path;

    # Email alerts, for now only the esports lab player reset. Grafana sends
    # from mayonejautomate@gmail.com, an account only for automated mail.
    # Its Google app password is in grafana-smtp-env.age.
    alerting = {
      emailTo = "me@jaspermayone.com";
      smtpUser = "mayonejautomate@gmail.com";
      fromAddress = "mayonejautomate@gmail.com";
      smtpEnvFile = config.age.secrets.grafana-smtp-env.path;
      # A push copy of every alert email, to the ntfy app on the phone.
      ntfy = {
        url = "https://ntfy.hogwarts.dev/alerts?template=grafana";
        envFile = config.age.secrets.grafana-ntfy-env.path;
      };
    };

    # One read-only account on quibbler's MariaDB, one datasource per database:
    # "DNS blocks" reads the Technitium query log, "Executor tool calls" reads
    # the archive the n8n workflow on floo fills. The database list and the
    # derived datasource uids are in the module's quibblerMysql.databases.
    quibblerMysql.passwordFile = config.age.secrets.grafana-dnslogs-password.path;

    # calendar-backend's Prometheus exporter on alastor (nix/modules/services/wit-calendar,
    # metricsPort). the tailnet policy (jaspermayone/infra) grants tag:app -> tag:ingress on
    # this port.
    extraScrapeConfigs = [
      {
        job_name = "wit-calendar";
        static_configs = [ { targets = [ "alastor.wildebeest-stargazer.ts.net:9394" ]; } ];
      }
      # The krater relay on alastor (nix/modules/services/krater-relay). Down
      # until its secrets exist. The relay sends its own ntfy messages.
      {
        job_name = "krater-relay";
        static_configs = [ { targets = [ "alastor.wildebeest-stargazer.ts.net:9169" ]; } ];
      }
      # talon, the hogwarts WireGuard edge (VyOS): its node exporter, with the
      # WireGuard handshake metrics that vyos/talon/wireguard-prom.sh writes.
      # Needs the "Nymphadora || [H] Remote VPN" pinhole in unifi/rules.py.
      {
        job_name = "talon";
        static_configs = [ { targets = [ "talon.hogwarts.internal:9100" ]; } ];
      }
    ]
    # The exporters above. Each app's metrics carry its own prefix
    # (sonarr_*, radarr_*, prowlarr_*), and the app label says which is which.
    ++ lib.optional (arrWithKey != { }) {
      job_name = "exportarr";
      static_configs = lib.mapAttrsToList (app: a: {
        targets = [ "127.0.0.1:${toString a.port}" ];
        labels.app = app;
      }) arrWithKey;
    };

    # Claude Code on the Macs sends OTLP here (configs/claude/settings.json).
    # Dashboard: "Claude Code".
    otelCollector.enable = true;
    tempo.enable = true;

    # Alerts by email when a probe fails for 5 minutes. Dashboard: "Service probes".
    # The telemetry module adds every host's atelier.probes to this list, so a
    # service in this flake declares its probe next to its router, not here.
    # This list is for services that are not in the flake.
    probes.targets = patchworkProbes;

    openrouter.keyFile =
      if hasOpenrouterKey then config.age.secrets.openrouter-usage-key.path else null;

    # For the TRMNL homelab status. The SF and PW DCs and resolvers need the
    # pinholes in unifi/rules.py ("Nymphadora || SF Infra - ...") first.
    extraWindowsTargets = map (h: "${h}:9182") tenantDcs;
    dnsProbes.targets = lib.concatMap (
      t:
      map (host: {
        inherit host;
        tenant = t.name;
      }) t.resolvers
    ) homelabTenants;
    pveExporter.envFile = if hasPveEnv then config.age.secrets.pve-exporter-env.path else null;

    snmpExporter = {
      enable = true;
      # Match the community string set in UniFi: Settings > System > SNMP
      community = "public";
      targets = [
        # Devices that support SNMP: gateway, core switch, APs
        # UDB bridges (10.10.3.13/.14) and USW Flex Mini (.15) do NOT support SNMP.
        # Infra moved to 10.10.3.0/24 on 2026-12-17; the US 48 is on DHCP (reserved .101).
        {
          address = "192.168.1.1";
          module = "if_mib";
          labels = {
            device = "36-old-quarry";
          };
        }
        {
          address = "10.10.3.101";
          module = "if_mib";
          labels = {
            device = "us-48-poe";
          };
        }
        {
          address = "10.10.3.10";
          module = "if_mib";
          labels = {
            device = "main-floor-ap";
          };
        }
        {
          address = "10.10.3.11";
          module = "if_mib";
          labels = {
            device = "office-ap";
          };
        }
        {
          address = "10.10.3.12";
          module = "if_mib";
          labels = {
            device = "kids-ap";
          };
        }
        # Printer on VLAN 40 — add IP once known (also requires firewall hole: VLAN 20 → VLAN 40 UDP 161)
        # { address = "10.100.40.x"; module = "printer_mib"; labels = { device = "printer"; }; }
      ];
    };
  };

  # ── TechSpot kiosk usage metrics ─────────────────────────────────────────────
  # Rows from the WIT kiosk arrive through alastor at
  # https://telemetry.hogwarts.dev/ingest/kiosk. Dashboard: "TechSpot Kiosk".
  # ── TRMNL homelab status ──────────────────────────────────────────────────────
  # Pushes the state of the lab to the "Homelab status" plugin (id 568060) on
  # the BWRY display every 15 minutes. Outbound HTTPS only.
  atelier.services.trmnl-homelab = lib.mkIf hasTrmnlWebhook {
    enable = true;
    webhookUrlFile = config.age.secrets.trmnl-homelab-webhook.path;
    tenants = homelabTenants;
    proxmox = {
      host = config.atelier.services.telemetry.pveExporter.target;
      envFile = if hasPveEnv then config.age.secrets.pve-exporter-env.path else null;
      pools = [
        {
          name = "rpool";
          role = "VM disks";
        }
        {
          name = "trunk";
          role = "VMs, backups";
        }
      ];
    };
    truenas = {
      host = "pensieve.hogwarts.internal";
      apiKeyFile = if hasTruenasKey then config.age.secrets.truenas-readonly-key.path else null;
    };
    dnsLogs.passwordFile = config.age.secrets.grafana-dnslogs-password.path;
    wireguard = { };
    # No takeover: the screen stays in the normal rotation, also with red
    # alerts (off since 2026-12-23).
  };

  atelier.services.techspot-kiosk = {
    enable = true;
    tokenFile = config.age.secrets.techspot-kiosk-token.path;
  };

  # ── DMARC reports ───────────────────────────────────────────────────────────
  # mayonejautomate@gmail.com is a member of both dmarc_reports Google Groups,
  # so it gets a copy of each aggregate report. dmarc-fetch reads it every 30
  # minutes with the same app password that Grafana sends with. Dashboard:
  # "DMARC". Digest on Monday, alert mail for new failing sources daily.
  atelier.services.dmarc = {
    enable = true;
    account = "mayonejautomate@gmail.com";
    passwordEnvFile = config.age.secrets.grafana-smtp-env.path;
    mailTo = "me@jaspermayone.com";
  };

  services.tailscale.enable = true;

  # ── Active Directory / SSSD ───────────────────────────────────────────────────
  # After deploying, SSH in and run once:
  #   sudo realm join -U Administrator hogwarts.internal
  security.krb5 = {
    enable = true;
    settings = {
      libdefaults = {
        default_realm = "HOGWARTS.INTERNAL";
        dns_lookup_realm = false;
        dns_lookup_kdc = true;
        default_tgs_enctypes = "aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96";
        default_tkt_enctypes = "aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96";
        permitted_enctypes = "aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96";
      };
      realms."HOGWARTS.INTERNAL" = {
        admin_server = "prongs.hogwarts.internal";
        kdc = "10.20.3.10";
      };
      domain_realm = {
        ".hogwarts.internal" = "HOGWARTS.INTERNAL";
        "hogwarts.internal" = "HOGWARTS.INTERNAL";
      };
    };
  };

  services.sssd = {
    enable = true;
    config = ''
      [sssd]
      domains = hogwarts.internal
      config_file_version = 2
      services = nss, pam, ssh

      [domain/hogwarts.internal]
      ad_domain = hogwarts.internal
      ad_server = 10.20.3.10
      krb5_realm = HOGWARTS.INTERNAL
      cache_credentials = True
      id_provider = ad
      access_provider = simple
      simple_allow_groups = Nymphadora Logon
      krb5_store_password_if_offline = True
      default_shell = /bin/bash
      ldap_id_mapping = True
      use_fully_qualified_names = False
      fallback_homedir = /home/%u
      ldap_user_ssh_public_key = altSecurityIdentities
    '';
  };

  # Don't fail on first boot before realm join — keytab won't exist yet
  systemd.services.sssd.unitConfig.ConditionPathExists = "/etc/krb5.keytab";

  # Create home dirs automatically on first AD-user login
  security.pam.services.sshd.makeHomeDir = true;

  # Domain Admins get passwordless sudo
  # Group name as normalised by SSSD (lowercase, space preserved)
  security.sudo.extraConfig = ''
    %domain\ admins ALL=(ALL) NOPASSWD: ALL
  '';

  # ── UniFi Poller ──────────────────────────────────────────────────────────────
  # Two containers with host networking, one per console, both writing to the
  # unifi database in InfluxDB on localhost:8086. Each "source" tag is the
  # controller URL. Both sites are "Default (default)", so the dashboards tell
  # them apart by Controller.
  #
  # unpoller: home (36 Old Quarry), the local controller. User and password
  # come from UP_UNIFI_DEFAULT_* in the agenix env file. It also serves the
  # Prometheus exporter on :9130. SAVE_DPI fills clientdpi for the "Client
  # DPI" dashboard: on UniFi Network 11 the legacy stat/sitedpi endpoints
  # return no rows, but unpoller 5.10.0 reads the integration DPI API
  # (checked 2026-11-22).
  #
  # unpoller-dorm: the dorm console (504 Suite, unifi/sites/dorm.py), through
  # api.ui.com, because nymphadora has no route to the dorm gateway. It is
  # pinned by console ID: without CONSOLE_ID unpoller discovers every console
  # the key sees and polls home a second time. api.ui.com allows 100 requests
  # a minute per console, and one poll walks many integration pages. In one
  # container with home on 2026-11-22, the 429s failed half of the polls and
  # dropped the home points of those polls too. So the dorm runs alone, every
  # 2 minutes, with no DPI (it pages the app list 200 at a time) and no
  # Prometheus exporter.
  systemd.services.unpoller = mkUnpoller {
    name = "unpoller";
    description = "UniFi Poller (home)";
    envFile = config.age.secrets.unpoller-env.path;
    secrets = [ config.age.secrets.unpoller-env ];
    args = [ "-e UP_UNIFI_DEFAULT_SAVE_DPI=true" ];
  };
  systemd.services.unpoller-dorm = mkUnpoller {
    name = "unpoller-dorm";
    description = "UniFi Poller (dorm, through api.ui.com)";
    secrets = [ config.age.secrets.unpoller-dorm-key ];
    args = [
      # --mount, not -v: a missing source fails the start, where -v would
      # make an empty directory and poll with no key.
      "--mount type=bind,source=${config.age.secrets.unpoller-dorm-key.path},target=/run/unpoller/dorm-key,readonly"
      "-e UP_INFLUXDB_INTERVAL=2m"
      "-e UP_PROMETHEUS_DISABLE=true"
      "-e UP_UNIFI_CONTROLLER_0_REMOTE=true"
      "-e UP_UNIFI_CONTROLLER_0_CONSOLE_ID=${dormConsole}"
      "-e UP_UNIFI_CONTROLLER_0_URL=https://api.ui.com/v1/connector/consoles/${dormConsole}"
      "-e UP_UNIFI_CONTROLLER_0_API_KEY=file:///run/unpoller/dorm-key"
      "-e UP_UNIFI_CONTROLLER_0_VERIFY_SSL=true"
      "-e UP_UNIFI_CONTROLLER_0_SAVE_DPI=false"
    ];
  };

  virtualisation.docker.enable = true;

  services.qemuGuest.enable = true;

  # nh-clean (../../modules/system/nh.nix) calls `nix` commands. Without
  # nix-command it failed every week, the store grew to 36G and the disk hit
  # 98% full on 2026-12-02. A manual collection then freed 21.8G.
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  # The journal reached 4.0G of a 63G disk and the disk hit 98% full on
  # 2026-12-02. Cap it.
  services.journald.extraConfig = ''
    SystemMaxUse=1G
  '';

  environment.systemPackages = with pkgs; [
    wget
    curl
    git
    htop
    jq
    influxdb # includes influx CLI (v1)
    adcli
    realmd
  ];

  system.stateVersion = "25.11";
}
