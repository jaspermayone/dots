# Alastor - NixOS server running frp tunnel service (named after Mad-Eye Moody)
{
  config,
  pkgs,
  lib,
  inputs,
  hostname,
  ...
}:

let
  # The nightly dump of the Weave database (castle.backup.services.weave).
  weaveDumpDir = "/var/backup/weave/nightly";

  # The krater relay (../../modules/services/krater-relay). It stays off until
  # all four secrets exist and git tracks them. The warning below names the
  # missing ones.
  relaySecretFiles = {
    krater-relay-key = ../../../secrets/krater-relay-key.age;
    krater-relay-peers = ../../../secrets/krater-relay-peers.age;
    krater-relay-blocked = ../../../secrets/krater-relay-blocked.age;
    krater-relay-ntfy = ../../../secrets/krater-relay-ntfy.age;
  };
  relayMissing = lib.filter (name: !builtins.pathExists relaySecretFiles.${name}) (
    lib.attrNames relaySecretFiles
  );
  hasRelay = relayMissing == [ ];
in

{
  imports = [
    ./hardware-configuration.nix
    ../../modules/system/age-identity
    ../../modules/services/frps
    ../../modules/services/status
    ../../modules/services/knot/sync.nix
    ../../modules/services/bluesky-pds/default.nix
    ../../modules/services/atuin-server
    ../../modules/services/restic
    ../../modules/services/supergateway-proxy
    ../../modules/services/crane-services
    ../../modules/services/traefik
    ../../modules/services/authentik
    ../../modules/services/img
    ../../modules/services/l4
    ../../modules/services/till-server
    ../../modules/services/basecamp-apps
    ../../modules/services/wit-calendar
    # Weave (Patchwork IDP): module, instance settings, deploy key, Traefik
    # routes and secrets all live in patchworklabsorg/infra.
    inputs.patchwork-infra.nixosModules.weave-alastor
    # Traefik routes to Patchwork things on the lab VMs: Quilt on batting and
    # the redirects on warp (Krater on weft later).
    inputs.patchwork-infra.nixosModules.edge-alastor
    ../../modules/services/phial
    ../../modules/services/mailtrail
    ../../modules/services/ntfy
    ../../modules/services/krater-relay
    inputs.strings.nixosModules.default
    inputs.tangled.nixosModules.knot
    inputs.tangled.nixosModules.spindle
  ];

  # System version
  system.stateVersion = "24.05";

  # Since the ESP moved to /boot/efi (see hardware-configuration.nix), grub
  # reads kernels from /nix/store and generations no longer consume ESP
  # space, so a normal rollback window is affordable again.
  boot.loader.grub.configurationLimit = 10;

  # Pinned during the 26.05 upgrade to keep a kernel jump (26.05 defaults to
  # 6.18) out of an already-large deploy. 6.12 LTS is supported through
  # Dec 2026; with the ESP relayout a 6.18 bump is now just a normal
  # switch + reboot whenever convenient.
  boot.kernelPackages = pkgs.linuxPackages_6_12;

  # Clean /tmp on boot
  boot.tmp.cleanOnBoot = true;

  # Hostname
  networking.hostName = hostname;

  # Nix settings
  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      trusted-users = [
        "root"
        "jsp"
      ];
      # No local builds at all. This 2-core/11G box serves production and sits
      # in swap. A rebuild took it down on 2026-07-29 with no limit, and again
      # on 2026-11-29 and 2026-12-03 with max-jobs = 1, each time a phial Go
      # build. With 0, nix only substitutes here: a build that reaches alastor
      # (deploy --remote-build, nixos-rebuild on the host, nh os switch) fails
      # at once with "unable to start any build". Build on remus and copy, as
      # deploy-rs does (remoteBuild = false in flake.nix).
      max-jobs = 0;
    };
    # Builds only get CPU/IO the services aren't using.
    daemonCPUSchedPolicy = "idle";
    daemonIOSchedClass = "idle";
    optimise.automatic = true;
  };

  # Backstop for the same incident: cap builder memory so a heavy compile
  # swap-thrashes its own cgroup instead of sshd and Traefik.
  systemd.services.nix-daemon.serviceConfig = {
    MemoryHigh = "6G";
    MemoryMax = "8G";
  };

  # Allow unfree packages
  nixpkgs.config.allowUnfree = true;

  # Timezone
  time.timeZone = "America/New_York";

  # Locale
  i18n.defaultLocale = "en_US.UTF-8";

  # Basic packages
  environment.systemPackages = with pkgs; [
    vim
    git
    htop
    curl
    jq
    tmux
    bluesky-pds
    inputs.agenix.packages.${pkgs.stdenv.hostPlatform.system}.default
  ];

  # Basecamp ONCE-style apps, run directly as Docker services behind Traefik
  # (see nix/modules/services/basecamp-apps). Bound to loopback; Traefik terminates TLS via
  # the cloudflare resolver. DNS: point each hostname at alastor.
  services.basecampApps.apps = {
    writebook = {
      image = "ghcr.io/basecamp/writebook";
      hostname = "writebook.hogwarts.dev";
      port = 8081;
    };
    campfire = {
      image = "ghcr.io/basecamp/once-campfire";
      hostname = "campfire.hogwarts.dev";
      port = 8082;
    };
    fizzy = {
      image = "ghcr.io/basecamp/fizzy";
      hostname = "fizzy.hogwarts.dev";
      port = 8083;
    };
  };

  # SMTP for the basecamp apps (email-based sign-in links won't deliver without
  # it). Reuses the DocuSeal Google Workspace app password (docuseal-smtp.age,
  # which holds just SMTP_PASSWORD=...); auth is the singlefeather.com account.
  # Sends as the fizzy@hogwarts.dev "send mail as" alias — deliverable under
  # hogwarts.dev's strict DMARC (p=reject) only once Google DKIM is enabled for
  # hogwarts.dev (Admin → Authenticate email → hogwarts.dev).
  services.basecampApps.smtpEnvironmentFile = config.age.secrets.docuseal-smtp.path;
  services.basecampApps.smtpSettings = {
    SMTP_ADDRESS = "smtp.gmail.com";
    SMTP_PORT = "587";
    SMTP_USERNAME = "jasper.mayone@singlefeather.com";
    MAILER_FROM_ADDRESS = "fizzy@hogwarts.dev";
  };

  # NH - NixOS helper. enable + clean come from ../../modules/system/nh.nix; only the
  # flake is host-specific.
  #
  # The repo this host is deployed from. This pointed at /home/jsp/dots, a
  # stale clone of the archived repo, so a manual `nh os switch` rolled the host
  # back to 2026-07. jsp has no GitHub key here, so `nh os switch` now fails
  # closed; deploy with deploy-rs from remus.
  programs.nh.flake = "git+ssh://git@github.com/jaspermayone/dots";

  # Enable SSH
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "prohibit-password";
      KbdInteractiveAuthentication = false;
      Macs = [
        "hmac-sha2-512-etm@openssh.com"
        "hmac-sha2-256-etm@openssh.com"
        "umac-128-etm@openssh.com"
        "hmac-sha2-512"
        "hmac-sha2-256"
      ];
    };
  };

  # Fail2ban for SSH protection
  services.fail2ban = {
    enable = true;
    maxretry = 5;
    # Never ban the tailnet: it is the way back in after a ban on a public address.
    ignoreIP = [
      "100.64.0.0/10"
      "fd7a:115c:a1e0::/48"
    ];
    # Each new ban of the same address is longer, up to one week.
    bantime-increment = {
      enable = true;
      maxtime = "168h";
      overalljails = true;
    };
    # The ban count comes from this history. The default of 1 day is shorter
    # than the longest ban, so the count would start again.
    daemonSettings.Definition.dbpurgeage = "30d";
  };

  # Tailscale VPN
  services.tailscale = {
    enable = true;
    useRoutingFeatures = "client";

    # alastor's only path to the hogwarts lab is the tailnet, and the authentik
    # LDAP source has to reach the DCs at 10.100.20.10 and .11. ollivander
    # advertises 10.100.20.0/24; see ansible/inventory/host_vars/ollivander.yml
    # for why that host and what it costs.
    #
    # useRoutingFeatures = "client" only prepares the kernel to accept routes.
    # It does NOT pass --accept-routes. Without this line the route was approved
    # on the tailnet, ollivander carried it, and alastor still sent 10.100.20.10
    # out its default gateway. Verified on the host 2026-08-25: RouteAll was
    # false and table 52 held peer /32s only.
    #
    # extraSetFlags, NOT extraUpFlags. extraUpFlags is applied by
    # tailscaled-autoconnect, which does nothing once a node is already
    # authenticated, and alastor has been logged in since it was built.
    # extraSetFlags runs `tailscale set` on every activation, so it applies.
    #
    # SAFE HERE ONLY BECAUSE NOTHING OVERLAPS: alastor's own subnets are
    # 10.0.0.0/24 and the Docker bridges in 172.16/12. --accept-routes takes
    # EVERY approved route, not just this one, so re-check that before a new
    # prefix is approved on the tailnet.
    extraSetFlags = [ "--accept-routes" ];
  };

  # The hogwarts DCs by name, for the authentik LDAP source "hogwarts-ad".
  #
  # The source speaks LDAPS and checks the DC certificate against the
  # Hogwarts-Root-CA keypair in authentik. Each DC certificate names only its
  # FQDN (prongs.hogwarts.internal, padfoot.hogwarts.internal), so the server
  # URI must use those names, and alastor cannot resolve them: the tailnet has
  # no split DNS for hogwarts.internal (checked 2026-10-31 with
  # `tailscale dns status`).
  #
  # Split DNS would also need a tailnet-wide DNS change and a grant for port
  # 53 to the DCs. Two static names on one host is the smaller change.
  #
  # REMOVE THIS when the tailnet carries split DNS for hogwarts.internal that
  # alastor can reach, or when a DC changes its address. A stale entry here
  # sends LDAPS to the wrong host, and the sync fails with a TLS error that
  # does not name the real cause.
  networking.hosts = {
    # The DCs moved from 10.100.20.10/.11 in the renumber (2026-12-16).
    "10.20.3.10" = [ "prongs.hogwarts.internal" ];
    "10.20.3.11" = [ "padfoot.hogwarts.internal" ];
  };

  # Docker
  virtualisation.docker = {
    enable = true;
    autoPrune = {
      enable = true;
      dates = "weekly";
    };
    daemon.settings = {
      log-driver = "json-file";
      log-opts = {
        max-size = "10m";
        max-file = "3";
      };
    };
  };

  # autoPrune removes untagged images only. Each deploy leaves a tagged image,
  # so 489 of them filled the disk to 92% (2026-12-24, #117). This is not
  # `--all` in autoPrune.flags: that also removes the build cache, and
  # wit-calendar-db builds its image from that cache at each start.
  systemd.services.docker-prune.serviceConfig.ExecStartPost =
    "${config.virtualisation.docker.package}/bin/docker image prune --all --force --filter until=168h";

  # User account
  users.users.jsp = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "docker"
    ];
    shell = pkgs.zsh;
    openssh.authorizedKeys.keys = import ../jsp-authorized-keys.nix;
  };

  programs.nix-ld.enable = true;
  programs.zsh.enable = true;
  security.sudo.wheelNeedsPassword = false;

  # Agenix secrets
  # Post-quantum age identity, made on first activation (see
  # ../../modules/system/age-identity). The module sets age.identityPaths: the
  # PQ key, plus the SSH ed25519 host key until every secret has post-quantum
  # recipients only (castle.ageIdentity.keepSshIdentities).
  castle.ageIdentity.enable = true;
  # Indexes the email that the mailtrail Workers archive.
  atelier.services.mailtrail = {
    enable = true;
    package = inputs.mailtrail.packages.${pkgs.stdenv.hostPlatform.system}.default;
    orgs = [
      "singlefeather"
      "patchwork"
    ];
    environmentFile = config.age.secrets.mailtrail-env.path;
  };

  age.secrets = {
    frps-token = {
      file = ../../../secrets/frps-token.age;
      mode = "400";
    };
    cloudflare-credentials = {
      file = ../../../secrets/cloudflare-credentials.age;
      mode = "400";
    };
    bore-token = {
      file = ../../../secrets/bore-token.age;
      mode = "400";
      owner = "jsp";
    };
    knot-sync-github-token = {
      file = ../../../secrets/knot-sync-github-token.age;
      mode = "400";
      owner = "git";
    };
    pds = {
      file = ../../../secrets/pds.age;
      mode = "600";
      owner = "pds";
      group = "pds";
    };
    pds-mailer = {
      file = ../../../secrets/pds-mailer.age;
      mode = "600";
      owner = "pds";
      group = "pds";
    };
    atuin-key = {
      file = ../../../secrets/atuin-key.age;
      path = "/home/jsp/.local/share/atuin/key";
      owner = "jsp";
      mode = "400";
    };
    strings-hogwarts = {
      file = ../../../secrets/strings-hogwarts.age;
      mode = "400";
    };
    strings-witcc = {
      file = ../../../secrets/strings-witcc.age;
      mode = "400";
    };
    # CLOUDFLARE_API_TOKEN=... for the mailtrail indexer: D1 Edit and
    # Workers R2 Storage Read on the Single Feather and Patchwork accounts.
    mailtrail-env = {
      file = ../../../secrets/mailtrail-env.age;
      mode = "400";
    };
    docuseal-smtp = {
      file = ../../../secrets/docuseal-smtp.age;
      mode = "400";
      owner = "nobody";
    };
    wit-calendar-env = {
      file = ../../../secrets/wit-calendar-env.age;
      mode = "400";
    };
    crane-services-token = {
      file = ../../../secrets/crane-services-token.age;
      mode = "400";
    };
    crane-services-hmac = {
      file = ../../../secrets/crane-services-hmac.age;
      mode = "400";
    };
    crane-services-jwt = {
      file = ../../../secrets/crane-services-jwt.age;
      mode = "400";
    };
    authentik-env = {
      file = ../../../secrets/authentik-env.age;
      mode = "400";
    };
    l4-env = {
      file = ../../../secrets/l4-env.age;
      mode = "400";
    };
    phial-env = {
      file = ../../../secrets/phial-env.age;
      mode = "400";
    };
    till-github-token = {
      file = ../../../secrets/till-github-token.age;
      mode = "400";
      # owner "till" is gone while till-server is disabled; default to root so
      # agenix can chown. Restore `owner = "till";` when re-enabling till-server.
    };
    till-server-env = {
      file = ../../../secrets/till-server-env.age;
      mode = "400";
      # owner "till" is gone while till-server is disabled; default to root.
      # Restore `owner = "till";` when re-enabling till-server.
    };
    # Restic backup credentials. env holds the B2 application key
    # (B2_ACCOUNT_ID / B2_ACCOUNT_KEY), repo holds the b2:bucket:path URL,
    # password holds the repository encryption password. All three are read by
    # systemd as root; no owner needed.
    #
    # env and password are shared with the other backed-up hosts, but the repo
    # URL is per host: every host runs its own weekly prune, and a prune
    # repacks the whole repository and holds an exclusive lock while it does.
    # Four hosts sharing one repository would repack it four times a week and
    # block each other's backups.
    restic-env = {
      file = ../../../secrets/restic-env.age;
      mode = "400";
    };
    restic-repo = {
      file = ../../../secrets/restic-repo-alastor.age;
      mode = "400";
    };
    restic-password = {
      file = ../../../secrets/restic-password.age;
      mode = "400";
    };
  }
  // lib.optionalAttrs hasRelay {
    krater-relay-key = {
      file = relaySecretFiles.krater-relay-key;
      mode = "400";
    };
    krater-relay-peers = {
      file = relaySecretFiles.krater-relay-peers;
      mode = "400";
    };
    # The relay's own user reads this one. No other account may.
    krater-relay-blocked = {
      file = relaySecretFiles.krater-relay-blocked;
      mode = "440";
      group = "krater-relay";
    };
    krater-relay-ntfy = {
      file = relaySecretFiles.krater-relay-ntfy;
      mode = "400";
    };
  };

  warnings =
    lib.optional (!hasRelay)
      "alastor: the krater relay is off. Missing in secrets/: ${lib.concatStringsSep ", " relayMissing}";

  # ── Services ────────────────────────────────────────────────────────────────

  # Ports of services outside atelier.services, for the check in
  # nix/modules/system/port-conflicts.nix. Add a line for each new one.
  atelier.ports = {
    traefik-http = 80;
    traefik-https = 443;
    bluesky-pds = config.services.bluesky-pds-hosting.port;
    bluesky-pds-stubs = 8092;
    crane-static = 8091;
    crane-ubo = 9001;
    crane-ext-proxy = 9002;
    crane-ext-proxy-2 = 9003;
    crane-accounts = 9004;
    crane-memory = 9005;
    docuseal = config.services.docuseal.port;
    docuseal-redis = 6380;
    frps-dashboard = 7400;
    img-static = 8095;
    knot = 5555;
    knot-internal = 5444;
    postgresql = config.services.postgresql.settings.port;
    soju = 6697;
    spindle = 6555;
    supergateway = 8094;
    weave = 3003;
    weave-staging = 3004;
    wit-calendar-backend-db = 5435;
    wit-mc = 25565;
  }
  // lib.mapAttrs' (
    n: app: lib.nameValuePair "basecamp-${n}" app.port
  ) config.services.basecampApps.apps
  // lib.mapAttrs' (n: i: lib.nameValuePair "strings-${n}" i.port) config.services.strings.instances;

  # FRP tunnel server
  atelier.services.frps = {
    enable = true;
    domain = "tun.hogwarts.channel";
    bindPort = 7000;
    vhostHTTPPort = 7080;
    authTokenFile = config.age.secrets.frps-token.path;
    enableTraefik = true;

    # Tunnels started with `bore --auth` ask for an Authentik sign-in first.
    # Every other tunnel stays open to whoever has the URL.
    auth.enable = true;
  };

  # Status monitoring (served on alastor.hogwarts.channel)
  atelier.services.status = {
    enable = true;
    hostname = "alastor";
    domain = "alastor.hogwarts.channel";
    services = [
      "frps"
      "traefik"
      "tailscaled"
      "tangled-knot"
      "tangled-spindle"
      "atuin-server"
      "strings-hogwarts"
      "strings-witcc"
      "docuseal"
      "redis-docuseal"
      "docker"
    ];
    remoteHosts = [
      "remus"
      "dippet"
    ];
  };

  # Tangled Knot server
  services.tangled.knot = {
    enable = true;
    package = inputs.tangled.packages.${pkgs.stdenv.hostPlatform.system}.knot;
    server = {
      owner = "did:plc:abgthiqrd7tczkafjm4ennbo";
      hostname = "knot.jaspermayone.com";
      listenAddr = "127.0.0.1:5555";
    };
  };

  # Tangled Spindle CI/CD runner
  services.tangled.spindle = {
    enable = true;
    package = inputs.tangled.packages.${pkgs.stdenv.hostPlatform.system}.spindle;
    server = {
      owner = "did:plc:abgthiqrd7tczkafjm4ennbo";
      hostname = "1.alastor.spindle.hogwarts.dev";
      listenAddr = "127.0.0.1:6555";
    };
  };

  services.bluesky-pds-hosting = {
    enable = true;
    hostname = "pds.hogwarts.dev";
    port = 3000;
    adminEmail = "pds-admin@hogwarts.dev";
    environmentFile = config.age.secrets.pds.path;
    mailerEnvironmentFile = config.age.secrets.pds-mailer.path;
    enableGatekeeper = false;
    enableAgeAssurance = true;
  };

  atelier.services.atuin-server = {
    enable = true;
    hostname = "atuin.hogwarts.dev";
  };

  # Private ntfy push server (nix/modules/services/ntfy). Topics are deny-all;
  # make the admin with `sudo ntfy user add --role=admin jsp` after the first deploy.
  atelier.services.ntfy = {
    enable = true;
    hostname = "ntfy.hogwarts.dev";
  };

  # The way out to the internet for jobs on partner compute: a WireGuard port on
  # the tailnet, in a network namespace of its own. Manual: docs/compute/relay.md
  # in patchworklabsorg/krater. Who may connect is in the peers secret, and the
  # networks that no job may reach are in the blocked secret.
  atelier.services.krater-relay = lib.mkIf hasRelay {
    enable = true;
    package = pkgs.callPackage ../../packages/krater-relay { };
    uplink = "enp0s6"; # read on the host on 2026-12-22, with 10.0.0.73 on it
    privateKeyFile = config.age.secrets.krater-relay-key.path;
    peersFile = config.age.secrets.krater-relay-peers.path;
    # Not the ntfy token: each alert reads it again, and a restart cuts all jobs off.
    secretFiles = lib.attrValues (removeAttrs relaySecretFiles [ "krater-relay-ntfy" ]);
    ntfyUrl = "https://ntfy.hogwarts.dev/krater-relay";
    ntfyTokenFile = config.age.secrets.krater-relay-ntfy.path;
    settings = {
      # The provider translates this address, so the host does not know it.
      host_addresses = [ "129.213.163.213" ];
      slots_per_machine = 2;
      blocked_file = config.age.secrets.krater-relay-blocked.path;
      # For 30 slots. 512 open connections each is what a slot has ports for.
      # total.connections must be at least the sum of the slots, and at most an
      # eighth of net.netfilter.nf_conntrack_max (262144 here).
      limits = {
        # Each way, in MiB. These two also set what the host accepts from a
        # machine before decryption, where `total` does not hold yet. 15000
        # packets of 1160 bytes are 16.6 MiB, so the byte limit comes first.
        mbytes_per_second = 15;
        packets_per_second = 15000;
        new_connections_per_second = 20;
        connections = 512;
        # More than an equal share (266), so that a slot can get a large model
        # more than once in a month. The total still stops all of them.
        gbytes_per_month = 500;
        # Also more than an equal share (66). A slot that uses it up loses the
        # internet until a person runs `krater-relay resume`.
        log_mbytes = 300;
      };
      # The host's CPU sets this: 2 cores, with about 0.3 of one in use. On
      # 2026-12-24 a plain tailnet transfer of 6.7 MB/s to remus cost 0.027 CPU
      # seconds for each MB. That leaves out the relay's own WireGuard, rules
      # and NAT, so it is a minimum: 0.6 of a core at 20 in one direction,
      # 1.1 in both. Measure with real jobs before you raise it.
      total = {
        mbytes_per_second = 20;
        packets_per_second = 20000;
        new_connections_per_second = 100;
        connections = 16384;
        # Each byte leaves the host once, and 10 TB a month out are free here.
        # The tunnels add about 10%, and more for small packets.
        gbytes_per_month = 8000;
        log_mbytes = 2000;
        min_free_mbytes = 4000;
      };
      log_days = 30;
    };
  };

  # Off since 2026-12-26 (#125). It watched an empty folder, so it never ran, and
  # its hook force-pushes with --prune: it would delete what exists only on
  # GitHub. A fast-forward-only mirror replaces it with the move to knot 2.
  jsp.services.knot-sync = {
    enable = false;
    repoDir = "/var/lib/knot/repos/did:plc:abgthiqrd7tczkafjm4ennbo";
    secretsFile = config.age.secrets.knot-sync-github-token.path;
  };

  # Nightly backups to Backblaze B2, pruned once a week by the repo-wide
  # restic-prune unit in nix/modules/services/restic.
  #
  # Two jobs rather than one per service. Hand-listing every service's dataDir
  # drifts the moment a service is added, and the failure is silent: the new
  # data is simply never backed up. /var/lib is the state directory for
  # everything on this host, so back that up whole and subtract what is large,
  # regenerable, or captured better another way.
  castle.backup = {
    enable = true;

    # /var/lib as one job plus a pg_dumpall; see nix/modules/services/restic for why the
    # whole tree goes in rather than a list of per-service dataDirs.
    machine.enable = true;
    machine.extraExclude = [
      # Regenerated by the service itself on next run.
      "/var/lib/status"

      # Working clones of repos that already live on GitHub.
      "/var/lib/l4/repo"
      "/var/lib/till-server/repo"
    ];

    # Docker named volumes are deliberately kept: basecamp-*, weave_storage and
    # wit_calendar_backend_storage are all Rails storage, not rebuildable.
    #
    # The varlib job copies the files of the containerised postgres instances
    # (/var/lib/weave/db, /var/lib/wit-calendar/db) while they run. Those files
    # change during the copy, so a restore from them can fail. Weave holds every
    # Patchwork account, so it also gets a dump. Do the same for wit-calendar if
    # it ever holds data worth it.
    #
    # The raw copy stays as a second way back until a dump has been restored
    # for real.
    #
    # Restore. `castle backup restore` only puts the dump file back on disk; it
    # does not load it. Choose "Inspect" and cd to the folder with the file.
    # Drop the queue database too: its jobs are newer than the dump and can
    # point at the wrong rows. db:prepare makes it again.
    #   systemctl stop weave-web   # stops weave-worker too
    #   docker exec weave-db psql -U weave -d postgres \
    #     -c 'DROP DATABASE IF EXISTS weave_production_queue WITH (FORCE)' \
    #     -c 'DROP DATABASE IF EXISTS weave_production WITH (FORCE)' \
    #     -c 'CREATE DATABASE weave_production OWNER weave'
    #   docker exec -i weave-db pg_restore -U weave -d weave_production \
    #     --no-owner --no-acl --single-transaction --exit-on-error \
    #     < weave_production.dump
    #   rm weave_production.dump   # member data, not encrypted as a whole
    #   systemctl start weave-web weave-worker
    services.weave = {
      paths = [ weaveDumpDir ];
      tags = [
        "service:weave"
        "host:${config.networking.hostName}"
      ];

      # Run through pkgs.writeScript, which adds no shebang.
      preBackup = ''
        #!${pkgs.runtimeShell}
        set -euo pipefail
        umask 077
        docker=${config.virtualisation.docker.package}/bin/docker
        dump=${weaveDumpDir}/weave_production.dump
        ${pkgs.coreutils}/bin/install -d -m 0700 ${weaveDumpDir}
        ${pkgs.coreutils}/bin/rm -f "$dump"

        # A missed run starts at boot, when the container may not be up yet.
        # -h: during its first setup the server listens on the socket only.
        for _ in $(${pkgs.coreutils}/bin/seq 60); do
          "$docker" exec weave-db pg_isready -q -U weave -h localhost && break
          ${pkgs.coreutils}/bin/sleep 2
        done

        # The limits are inside the container: stopping this unit would leave a
        # pg_dump there that waits for a lock and holds others.
        "$docker" exec weave-db timeout 50m \
          pg_dump --lock-wait-timeout=5min -U weave -Fc weave_production > "$dump"
        # A dump that pg_restore cannot list is no backup: fail the job.
        "$docker" exec -i weave-db pg_restore --list < "$dump" > /dev/null
      '';

      # The dump holds member data. Keep it only while the snapshot needs it.
      postBackup = ''
        #!${pkgs.runtimeShell}
        ${pkgs.coreutils}/bin/rm -f ${weaveDumpDir}/weave_production.dump
      '';
    };
  };

  # Without a retry, a database that is down at 02:00 costs a whole night. The
  # timeout stops a dump that hangs, so the failure shows.
  systemd.services.restic-backups-weave = {
    startLimitIntervalSec = 6 * 60 * 60;
    startLimitBurst = 4;
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "15min";
      TimeoutStartSec = "1h";
    };
  };

  services.strings.instances = {
    hogwarts = {
      enable = true;
      baseUrl = "https://str.hogwarts.dev";
      port = 3100;
      username = "jsp";
      passwordFile = config.age.secrets.strings-hogwarts.path;
    };
    witcc = {
      enable = true;
      baseUrl = "https://str.witcc.dev";
      port = 3101;
      username = "witcc";
      passwordFile = config.age.secrets.strings-witcc.path;
    };
  };

  services.docuseal = {
    enable = true;
    port = 3200;
    host = "127.0.0.1";
    redis.createLocally = true;
    extraConfig = {
      REDIS_URL = "redis://localhost:6380";
    };
    # SMTP is configured via the DocuSeal UI (Settings → Email) with Noverify.
    # Do NOT set SMTP_ADDRESS or other SMTP_* env vars here — when SMTP_ADDRESS
    # is present in the env the ActionMailerConfigsInterceptor short-circuits and
    # uses the env-var path, which has no openssl_verify_mode support in 2.2.0,
    # causing CRL certificate errors. The DB/UI path correctly applies VERIFY_NONE.
  };

  services.redis.servers.docuseal.port = lib.mkForce 6380;

  # phial memory server (MCP + web UI). It uses the confidential Authentik
  # provider "lard" (client id lard), kept from the lard days: the same client
  # issues and introspects the tokens, and the tokens carry aud = lard. Each
  # allowed user gets its own store under /var/lib/phial/users; shared pools
  # live under /var/lib/phial/pools. The browser UI signs in through Authentik
  # (https://phial.hogwarts.dev/auth/callback is a redirect URI on the
  # provider). Extraction uses Claude Haiku 5.5 through the Claude API; the
  # key is PHIAL_LLM_API_KEY in phial-env.age, and without it extraction
  # stays off and sessions queue.
  atelier.services.phial = {
    enable = true;
    hostname = "phial.hogwarts.dev";
    primaryUser = "jsp";
    issuer = "https://a.hogwarts.dev/application/o/lard/";
    introspectionURL = "https://a.hogwarts.dev/application/o/introspect/";
    # lard: the confidential client phial itself uses (UI sign-in and token
    # introspection; its secret lives only in phial-env.age). phial-clients:
    # the public PKCE client for Claude Code and phial-client, federated
    # with lard in Authentik so lard's credentials can introspect its tokens.
    # Keep phial-clients dedicated to phial: Authentik sets aud to the client
    # id, so a token from it for any other resource would pass this check.
    clientID = "lard";
    acceptedAudiences = [
      "lard"
      "phial-clients"
    ];
    allowedUsers = [ "jsp" ]; # Authentik sub (sub mode: username)
    # phial-client asks for the same three scopes by default.
    requiredScopes = [
      "openid"
      "profile"
      "offline_access"
    ];
    uiLogin = "oauth";
    # Lets a hosted MCP client register itself, which Authentik cannot do for
    # it. Turning this on is a three-step order, and skipping a step fails
    # quietly rather than loudly:
    #   1. Add https://phial.hogwarts.dev/oauth/callback to the lard client's
    #      redirect URIs in Authentik. Without it the upstream refuses every
    #      proxied sign-in at the last hop.
    #   2. Bump nix/packages/phial to 0.1.10 or newer. An older binary ignores
    #      proxy_registration and reports nothing.
    #   3. Set this to true and deploy.
    # "lard" is already in acceptedAudiences above, which is what proxied
    # tokens carry in aud, so that part needs no change.
    proxyRegistration = true;
    # phial-clients is the public PKCE client Claude Code and phial-client
    # use. Without it here, turning the proxy on takes away its loopback
    # redirect URI and the device grant, and phial-client login breaks.
    firstPartyClients = [ "phial-clients" ];
    llm = {
      provider = "anthropic";
      # Sonnet 5.5 since 2026-12-11: the org gets $200 of API credit a
      # month and Haiku used about $3 of it. Go back to claude-haiku-5-5
      # if the credit ends or the bill goes past it.
      model = "claude-sonnet-5-5";
    };
    environmentFile = config.age.secrets.phial-env.path;
  };

  # Authentik identity provider
  atelier.services.authentik = {
    enable = true;
    hostname = "a.hogwarts.dev";
    environmentFile = config.age.secrets.authentik-env.path;
  };

  # PostgreSQL for till
  services.postgresql = {
    enable = true;
    package = pkgs.postgresql_16;
    ensureUsers = [
      {
        name = "till";
        ensureDBOwnership = true;
      }
    ];
    ensureDatabases = [ "till" ];
    authentication = pkgs.lib.mkOverride 10 ''
      local all all trust
      host all all 127.0.0.1/32 scram-sha-256
      host all all ::1/128 scram-sha-256
    '';
  };

  # WIT Coding Club calendar backend
  atelier.services.wit-calendar = {
    enable = true;
    hostname = "calendar.witcc.dev";
    image = "ghcr.io/witcodingclub/calendar-backend:main";
    # Prometheus on nymphadora scrapes this over the tailnet.
    metricsPort = 9394;
    environmentFile = config.age.secrets.wit-calendar-env.path;
    environmentFileSource = config.age.secrets.wit-calendar-env.file;
    deployAuthorizedKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFPR0KgNpNxd34CwP1X9B4tKoQdAwa42WvJZdP1p2RTl github-actions-wit-calendar-deploy"
    ];
  };

  # l4 image CDN
  atelier.services.l4 = {
    enable = true;
    hostname = "l4.jaspermayone.com";
    environmentFile = config.age.secrets.l4-env.path;
  };

  # till API server
  atelier.services.till-server = {
    # Temporarily disabled: till-server-sync fails on an expired/revoked GitHub
    # token (403 on git pull). Re-enable once the token is refreshed.
    enable = false;
    hostname = "api.usetill.dev";
    repoTokenFile = config.age.secrets.till-github-token.path;
    environmentFile = config.age.secrets.till-server-env.path;
    deployAuthorizedKeys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBUyblP9vb4cO17t8rlWCTn7HkzrBKIy/ndd5yJloqll github-actions-till-deploy"
    ];
  };

  # img static site (Authentik-protected)
  atelier.services.img = {
    enable = true;
    hostname = "img.hogwarts.dev";
    authentikHostname = "a.hogwarts.dev";
  };

  # Crane browser services
  crane.services = {
    # Temporarily disabled: crane-services-sync fails on an expired/invalid
    # GitHub token (password auth no longer supported). Re-enable once the
    # token is refreshed.
    enable = false;
    hostname = "services.cranebrowser.com";
    proxyBaseUrl = "https://services.cranebrowser.com/ext";
    uboProxyBaseUrl = "https://services.cranebrowser.com/ubo/";
    repoTokenFile = config.age.secrets.crane-services-token.path;
    hmacSecretFile = config.age.secrets.crane-services-hmac.path;
    jwtSecretFile = config.age.secrets.crane-services-jwt.path;
    behindProxy = true;
    openFirewall = false;
  };

  # ── nginx ────────────────────────────────────────────────────────────────────
  # Port 8091: crane-services static files (bangs.json, filters/, robots.txt)
  # Ports 8092, 8095 are handled by bluesky-pds and img modules respectively.
  services.nginx = {
    enable = true;
    virtualHosts."crane-static" = {
      listen = [
        {
          addr = "127.0.0.1";
          port = 8091;
        }
      ];
      locations."/robots.txt" = {
        extraConfig = ''
          add_header Content-Type text/plain;
          return 200 "User-agent: *\nDisallow: /\n";
        '';
      };
      locations."/bangs.json" = {
        root = "/opt/crane-services/svc/bangs";
        extraConfig = ''
          add_header Cache-Control "public, max-age=86400, stale-if-error=604800";
          add_header Access-Control-Allow-Origin *;
        '';
      };
      locations."/filters/" = {
        alias = "/opt/crane-services/filters/";
        extraConfig = ''
          add_header Cache-Control "public, max-age=3600, stale-if-error=86400";
          add_header Access-Control-Allow-Origin *;
        '';
      };
    };
  };

  # ── soju IRC bouncer ─────────────────────────────────────────────────────────
  services.soju = {
    enable = true;
    hostName = "irc.hogwarts.dev";
    listen = [ ":6697" ];
    tlsCertificate = "/var/lib/acme/irc.hogwarts.dev/fullchain.pem";
    tlsCertificateKey = "/var/lib/acme/irc.hogwarts.dev/key.pem";
    enableMessageLogging = true;
    acceptProxyIP = [ ];
  };

  # Let soju read ACME certs (DynamicUser needs the group explicitly)
  systemd.services.soju.serviceConfig.SupplementaryGroups = [ "acme" ];

  # TLS cert for soju via Let's Encrypt (Cloudflare DNS-01 challenge)
  security.acme = {
    acceptTerms = true;
    defaults.email = "webmaster@hogwarts.dev";
    certs."irc.hogwarts.dev" = {
      dnsProvider = "cloudflare";
      reloadServices = [ "soju" ];
      environmentFile = config.age.secrets.cloudflare-credentials.path;
    };
  };

  # ── Traefik ──────────────────────────────────────────────────────────────────
  # Runs as its own Docker Compose stack (nix/modules/services/traefik) so it is fully
  # decoupled from the NixOS rebuild cycle. Dynamic config fragments in
  # /etc/traefik/conf.d/ are still written by NixOS modules below and
  # hot-reloaded by Traefik without a container restart.
  services.traefik-compose = {
    enable = true;
    acmeEmail = "webmaster@hogwarts.dev";
    cloudflareCredentialsFile = config.age.secrets.cloudflare-credentials.path;
    openFirewall = false; # ports opened explicitly in networking.firewall below
  };

  # Dynamic config fragment for services hosted directly in this file
  # (knot, strings, docuseal, plex, crane, spindle). Weave's weave and
  # weave-staging routers come from patchwork-infra (/etc/traefik/conf.d/weave.toml).
  environment.etc."traefik/conf.d/alastor.toml" = {
    source = (pkgs.formats.toml { }).generate "alastor.toml" {
      http = {
        routers = {
          knot = {
            rule = "Host(`knot.jaspermayone.com`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "knot";
          };
          str-hogwarts = {
            rule = "Host(`str.hogwarts.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "str-hogwarts";
          };
          str-witcc = {
            rule = "Host(`str.witcc.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "str-witcc";
          };
          # server-calendar routing moved to nix/modules/services/wit-calendar (wit-calendar.toml)
          spindle = {
            rule = "Host(`1.alastor.spindle.hogwarts.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "spindle";
          };
          docuseal = {
            rule = "Host(`sign.singlefeather.com`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "docuseal";
          };
          plex = {
            rule = "Host(`plex.hogwarts.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "plex";
          };
          # services.cranebrowser.com — root: redirect to main site
          crane-root = {
            rule = "Host(`services.cranebrowser.com`) && Path(`/`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "crane-root-redirect"
            ];
            service = "crane-noop";
            priority = 30;
          };
          # /robots.txt
          crane-robots = {
            rule = "Host(`services.cranebrowser.com`) && Path(`/robots.txt`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "crane-static";
            priority = 25;
          };
          # /bangs.json
          crane-bangs = {
            rule = "Host(`services.cranebrowser.com`) && Path(`/bangs.json`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "crane-static";
            priority = 25;
          };
          # /filters/*
          crane-filters = {
            rule = "Host(`services.cranebrowser.com`) && PathPrefix(`/filters/`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "crane-static";
            priority = 25;
          };
          # /updates/mac* — proxy upstream
          crane-updates = {
            rule = "Host(`services.cranebrowser.com`) && PathPrefix(`/updates/mac`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "crane-updates";
            priority = 25;
          };
          # /ext/* — ext proxy (port 9002/9003); strip /ext prefix so proxy sees /proxy, /cws_snippet, etc.
          crane-ext = {
            rule = "Host(`services.cranebrowser.com`) && PathPrefix(`/ext/`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "crane-strip-ext"
            ];
            service = "crane-ext";
            priority = 20;
          };
          # /com* — ext proxy (no prefix stripping; proxy handles /com directly)
          crane-com = {
            rule = "Host(`services.cranebrowser.com`) && PathPrefix(`/com`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "crane-ext";
            priority = 20;
          };
          # /ubo/* — ubo proxy (port 9001); strip /ubo prefix so proxy sees /assets.json, etc.
          crane-ubo = {
            rule = "Host(`services.cranebrowser.com`) && PathPrefix(`/ubo/`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "crane-strip-ubo"
            ];
            service = "crane-ubo";
            priority = 20;
          };
          # /accounts/* — accounts service (port 9004)
          crane-accounts = {
            rule = "Host(`services.cranebrowser.com`) && PathPrefix(`/accounts/`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "crane-accounts";
            priority = 20;
          };
          # /memory/* — memory service (port 9005)
          crane-memory = {
            rule = "Host(`services.cranebrowser.com`) && PathPrefix(`/memory/`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "crane-memory";
            priority = 20;
          };
        };
        middlewares = {
          # Global HSTS middleware — referenced as "hsts" by all file-provider routers
          hsts.headers = {
            stsSeconds = 31536000;
            stsIncludeSubdomains = true;
            stsPreload = true;
          };
          crane-root-redirect.redirectRegex = {
            regex = ".*";
            replacement = "https://cranebrowser.com";
            permanent = false;
          };
          crane-strip-ext.stripPrefix.prefixes = [ "/ext" ];
          crane-strip-ubo.stripPrefix.prefixes = [ "/ubo" ];
        };
        services = {
          knot.loadBalancer.servers = [ { url = "http://127.0.0.1:5555"; } ];
          str-hogwarts.loadBalancer.servers = [ { url = "http://127.0.0.1:3100"; } ];
          str-witcc.loadBalancer.servers = [ { url = "http://127.0.0.1:3101"; } ];
          spindle.loadBalancer.servers = [ { url = "http://127.0.0.1:6555"; } ];
          docuseal.loadBalancer.servers = [ { url = "http://127.0.0.1:3200"; } ];
          # pensieve's LAN address over ollivander's route, not its tailnet
          # name: that node is tag:vmix and fenced to remus (see arr.toml).
          # Plex sees ollivander's SNAT address (10.20.3.62), which is in
          # its allowedNetworks (10.0.0.0/8, no sign-in). Plex does not apply
          # that list to a request with a non-empty X-Forwarded-For, whatever
          # the value (tested 2026-11-21 on /library/sections: 401 for
          # 10.1.2.3, "10.1.2.3, 203.0.113.9, 172.68.1.1", 127.0.0.1 and
          # 192.168.1.5; 200 with no header, an empty one, X-Real-IP or
          # Forwarded). Traefik always sets X-Forwarded-For. Recheck with an
          # unauthenticated GET of https://plex.hogwarts.dev/library/sections
          # (expect 401) after a Plex update. Tailnet members on ollivander's
          # route also reach :32400 directly with no sign-in (member grant).
          plex.loadBalancer.servers = [ { url = "http://10.20.3.21:32400"; } ];
          crane-static.loadBalancer.servers = [ { url = "http://127.0.0.1:8091"; } ];
          crane-ext.loadBalancer.servers = [
            { url = "http://127.0.0.1:9002"; }
            { url = "http://127.0.0.1:9003"; }
          ];
          crane-ubo.loadBalancer.servers = [ { url = "http://127.0.0.1:9001"; } ];
          crane-updates.loadBalancer.servers = [ { url = "https://updates.cranebrowser.com"; } ];
          crane-accounts.loadBalancer.servers = [ { url = "http://127.0.0.1:9004"; } ];
          crane-memory.loadBalancer.servers = [ { url = "http://127.0.0.1:9005"; } ];
          # Dummy backend for the redirect router (never actually contacted)
          crane-noop.loadBalancer.servers = [ { url = "http://127.0.0.1:1"; } ];
        };
      };
    };
  };

  # Gringotts password manager (Vaultwarden) — proxied via Tailscale MagicDNS
  environment.etc."traefik/conf.d/pass.toml" = {
    source = (pkgs.formats.toml { }).generate "pass.toml" {
      http = {
        routers.pass = {
          rule = "Host(`pass.hogwarts.dev`)";
          entryPoints = [ "websecure" ];
          tls.certResolver = "cloudflare";
          middlewares = [
            "hsts"
            "pass-no-cache"
            "pass-compress"
          ];
          service = "pass";
        };
        middlewares = {
          pass-no-cache.headers.customResponseHeaders = {
            Cache-Control = "no-store";
            Pragma = "no-cache";
          };
          pass-compress.compress = { };
        };
        services.pass.loadBalancer.servers = [
          { url = "http://gringotts.wildebeest-stargazer.ts.net:80"; }
        ];
      };
    };
  };

  # Flourish (LinkAce bookmarks) — proxied via Tailscale MagicDNS.
  #
  # The host is flourish, not pince: pince is the Koha ILS. The name was wrong
  # here from the start and the router has always pointed at flourish, so this
  # is a comment fix and not a change of target.
  #
  # NO forwardAuth, deliberately, unlike koha-admin and tabby. LinkAce speaks
  # OIDC to Authentik itself (SSO_AUTHENTIK_*, with REGULAR_LOGIN_DISABLED),
  # so the browser side needs no gate, and /api/v2 must not have one: it
  # authenticates with a bearer token and no API client can complete a
  # forward-auth redirect. The consequence is that a LinkAce API token is a
  # full credential reachable from the public internet. See ansible/linkace.yml.
  environment.etc."traefik/conf.d/linkace.toml" = {
    source = (pkgs.formats.toml { }).generate "linkace.toml" {
      http = {
        routers.linkace = {
          rule = "Host(`linkace.hogwarts.dev`)";
          entryPoints = [ "websecure" ];
          tls.certResolver = "cloudflare";
          middlewares = [
            "hsts"
            "linkace-https"
          ];
          service = "linkace";
        };
        middlewares.linkace-https.headers.customRequestHeaders = {
          "X-Forwarded-Proto" = "https";
          "X-Forwarded-Port" = "";
        };
        services.linkace.loadBalancer.servers = [
          { url = "http://flourish.wildebeest-stargazer.ts.net:80"; }
        ];
      };
    };
  };

  # Probed from nymphadora (nix/modules/system/probes). The services with a
  # module of their own declare their probe in that module.
  atelier.probes = [
    # The roommates' Claude chat on rosmerta, through the router below.
    # /health answers without a sign-in. It does not cover Open Terminal:
    # rosmerta's open-terminal-watchdog restarts that one.
    {
      url = "https://chat.hogwarts.dev/health";
      service = "chat";
      labels.org = "hogwarts";
    }
    {
      url = "https://knot.jaspermayone.com/";
      service = "knot";
    }
  ];

  # Open WebUI Claude chat for guests on rosmerta
  # (nix/modules/services/chat, docs/rosmerta.md), proxied via Tailscale
  # MagicDNS. tag:ingress -> tag:app already allows tcp:3000. No
  # forwardAuth: Open WebUI speaks OIDC to Authentik itself and has no login
  # form, and its API clients could not complete a forward-auth redirect.
  environment.etc."traefik/conf.d/chat.toml" = {
    source = (pkgs.formats.toml { }).generate "chat.toml" {
      http = {
        routers.chat = {
          rule = "Host(`chat.hogwarts.dev`)";
          entryPoints = [ "websecure" ];
          tls.certResolver = "cloudflare";
          middlewares = [ "hsts" ];
          service = "chat";
        };
        services.chat.loadBalancer.servers = [
          { url = "http://rosmerta.wildebeest-stargazer.ts.net:3000"; }
        ];
      };
    };
  };

  # phish.directory on arthur (nix/modules/services/phish-directory,
  # docs/arthur.md), proxied via Tailscale MagicDNS. arthur has two web slots,
  # on 3000 and 3002, and only one serves outside a deploy. The health check
  # takes the stopped slot out. tag:ingress -> tag:app already allows both
  # ports. The app sets assume_ssl, so /up answers 200 over plain HTTP.
  #
  # The record is proxied by Cloudflare. The websecure entrypoint trusts
  # Cloudflare's ranges, so X-Forwarded-For keeps the client and gets the
  # Cloudflare edge appended; the app trusts those ranges in turn.
  environment.etc."traefik/conf.d/phish-directory.toml" = {
    source = (pkgs.formats.toml { }).generate "phish-directory.toml" {
      http = {
        routers = {
          phish-directory = {
            rule = "Host(`phish.directory`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "phish-directory-headers" ];
            service = "phish-directory";
          };
          # GET and HEAD only: a request that reaches a slot in the moment it
          # stops is sent again to the other slot. Never for POST and the
          # other methods, which a retry could apply twice. The longer rule
          # wins over the router above.
          phish-directory-safe = {
            rule = "Host(`phish.directory`) && (Method(`GET`) || Method(`HEAD`))";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "phish-directory-headers"
              "phish-directory-retry"
            ];
            service = "phish-directory";
          };
        };
        # Not the shared "hsts" middleware: it sends includeSubDomains and
        # preload, which phish.directory has not opted in to.
        # An empty value removes the request header. Nothing in front of the
        # app writes `Forwarded`, so only a client would, to choose its
        # address (the app ignores it too, config/client_ip.rb).
        middlewares.phish-directory-headers.headers = {
          stsSeconds = 31536000;
          customRequestHeaders.Forwarded = "";
        };
        middlewares.phish-directory-retry.retry.attempts = 2;
        services.phish-directory.loadBalancer = {
          servers = [
            { url = "http://arthur.wildebeest-stargazer.ts.net:3000"; }
            { url = "http://arthur.wildebeest-stargazer.ts.net:3002"; }
          ];
          healthCheck = {
            path = "/up";
            interval = "5s";
            timeout = "2s";
          };
        };
      };
    };
  };

  # Nymphadora telemetry (Grafana) — proxied via Tailscale MagicDNS
  environment.etc."traefik/conf.d/nymphadora.toml" = {
    source = (pkgs.formats.toml { }).generate "nymphadora.toml" {
      http = {
        routers.grafana-telemetry = {
          rule = "Host(`telemetry.hogwarts.dev`)";
          entryPoints = [ "websecure" ];
          tls.certResolver = "cloudflare";
          middlewares = [ "hsts" ];
          service = "grafana-telemetry";
        };
        services.grafana-telemetry.loadBalancer.servers = [
          { url = "http://nymphadora.wildebeest-stargazer.ts.net:3000"; }
        ];

        # TechSpot kiosk ingest (nix/modules/services/techspot-kiosk). A Power Automate
        # flow in the WIT tenant posts kiosk rows here. The service checks a
        # bearer token itself, so no Authentik middleware: a forward-auth
        # would refuse every post. Traefik ranks a longer rule first, so this
        # path wins over the Grafana router on the same host.
        routers.techspot-kiosk-ingest = {
          rule = "Host(`telemetry.hogwarts.dev`) && PathPrefix(`/ingest/kiosk`)";
          entryPoints = [ "websecure" ];
          tls.certResolver = "cloudflare";
          middlewares = [
            "hsts"
            "techspot-kiosk-ingest-limit"
          ];
          service = "techspot-kiosk-ingest";
        };
        # The flow runs every 15 minutes. This only stops a flood.
        middlewares.techspot-kiosk-ingest-limit.rateLimit = {
          average = 10;
          period = "1m";
          burst = 20;
        };
        services.techspot-kiosk-ingest.loadBalancer.servers = [
          { url = "http://nymphadora.wildebeest-stargazer.ts.net:9481"; }
        ];
      };
    };
  };

  # Proxmox VE — proxied via Tailscale MagicDNS, protected by Authentik
  # Backend is HTTPS with a self-signed cert; insecureSkipVerify bypasses that.
  environment.etc."traefik/conf.d/pve.toml" = {
    source = (pkgs.formats.toml { }).generate "pve.toml" {
      http = {
        # proxmox.hogwarts.dev is the old lab's name for this UI. It is kept as
        # a redirect, not as a second Host on the routers below. The Authentik
        # proxy provider has ONE external host, so a second hostname would take
        # the sign-in redirect to pve.hogwarts.dev and strand the user there.
        # One authenticated origin, one cookie domain, no half-working alias.
        middlewares.proxmox-to-pve.redirectRegex = {
          regex = "^https?://proxmox\\.hogwarts\\.dev/(.*)";
          replacement = "https://pve.hogwarts.dev/\${1}";
          permanent = true;
        };
        middlewares.pve-auth.forwardAuth = {
          address = "http://127.0.0.1:9000/outpost.goauthentik.io/auth/traefik";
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
          trustForwardHeader = true;
        };
        routers = {
          proxmox-alias = {
            rule = "Host(`proxmox.hogwarts.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            # No pve-auth here on purpose: the redirect must answer before any
            # sign-in, or the user authenticates against a name that is about
            # to send them somewhere else. `service` is required by Traefik but
            # is never reached; the middleware terminates the request.
            middlewares = [
              "hsts"
              "proxmox-to-pve"
            ];
            service = "pve";
            priority = 10;
          };
          pve-outpost = {
            rule = "Host(`pve.hogwarts.dev`) && PathPrefix(`/outpost.goauthentik.io`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "pve-authentik-outpost";
            priority = 30;
          };
          pve-ws = {
            rule = "Host(`pve.hogwarts.dev`) && PathRegexp(`/api2/json/nodes/.+/(vncwebsocket|termproxy|spiceproxy)`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "pve";
            priority = 20;
          };
          pve = {
            rule = "Host(`pve.hogwarts.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "pve-auth"
            ];
            service = "pve";
            priority = 10;
          };
        };
        services = {
          pve = {
            loadBalancer = {
              serversTransport = "pve-transport";
              servers = [ { url = "https://pve.wildebeest-stargazer.ts.net:8006"; } ];
            };
          };
          pve-authentik-outpost.loadBalancer.servers = [
            { url = "http://127.0.0.1:9000"; }
          ];
        };
        serversTransports.pve-transport.insecureSkipVerify = true;
      };
    };
  };

  # Skeeter Umami (analytics) — proxied via Tailscale MagicDNS, dashboard behind Authentik
  # /script.js and /api/send are excluded so visitor browsers can load the
  # tracker and POST events without auth.
  environment.etc."traefik/conf.d/umami.toml" = {
    source = (pkgs.formats.toml { }).generate "umami.toml" {
      http = {
        middlewares.umami-auth.forwardAuth = {
          address = "http://127.0.0.1:9000/outpost.goauthentik.io/auth/traefik";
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
          trustForwardHeader = true;
        };
        routers = {
          umami-outpost = {
            rule = "Host(`umami.hogwarts.dev`) && PathPrefix(`/outpost.goauthentik.io`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "umami-authentik-outpost";
            priority = 30;
          };
          umami-tracking = {
            rule = "Host(`umami.hogwarts.dev`) && (PathPrefix(`/api/send`) || Path(`/script.js`))";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "umami";
            priority = 20;
          };
          umami = {
            rule = "Host(`umami.hogwarts.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "umami-auth"
            ];
            service = "umami";
            priority = 10;
          };
        };
        services = {
          umami.loadBalancer.servers = [
            { url = "http://skeeter.wildebeest-stargazer.ts.net:3000"; }
          ];
          umami-authentik-outpost.loadBalancer.servers = [
            { url = "http://127.0.0.1:9000"; }
          ];
        };
      };
    };
  };

  # Floo n8n (workflow automation) — proxied via Tailscale MagicDNS, protected by Authentik
  environment.etc."traefik/conf.d/n8n.toml" = {
    source = (pkgs.formats.toml { }).generate "n8n.toml" {
      http = {
        middlewares.n8n-auth.forwardAuth = {
          address = "http://127.0.0.1:9000/outpost.goauthentik.io/auth/traefik";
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
          trustForwardHeader = true;
        };
        routers = {
          n8n-outpost = {
            rule = "Host(`n8n.hogwarts.dev`) && PathPrefix(`/outpost.goauthentik.io`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "n8n-authentik-outpost";
            priority = 20;
          };
          # n8n's public REST API, with no forwardAuth. Authentik's forward
          # auth answers an unauthenticated request with a 302 to its login
          # page, which an API client cannot follow, so every API call from
          # an agent or a script failed. n8n authenticates /api/v1 itself
          # with the X-N8N-API-KEY header, so this path is not unprotected.
          # Only /api/ is exempt. /rest/ is the editor's own backend, it
          # trusts a browser session cookie, and it must stay behind
          # Authentik. Remove this router if the public API is disabled on
          # floo (N8N_PUBLIC_API_DISABLED).
          n8n-api = {
            rule = "Host(`n8n.hogwarts.dev`) && PathPrefix(`/api/`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "n8n";
            priority = 30;
          };
          # n8n's built-in MCP server and the OAuth endpoints it needs, with no
          # forwardAuth, for the same reason as n8n-api: Authentik answers an
          # unauthenticated request with a 302 to its login page, and an MCP
          # client cannot follow it. A hosted client (Executor) then refuses
          # the server with "This MCP server redirected the request (HTTP
          # 302)".
          #
          # These paths are not unprotected. n8n implements the MCP
          # authorization spec itself: /mcp-server/http and /mcp-server/sse
          # answer 401 with `WWW-Authenticate: Bearer realm="n8n MCP Server"`,
          # the two .well-known documents are the RFC 9728 and RFC 8414
          # metadata that the spec requires to be public, and /mcp-oauth/
          # register, token and revoke are the client-to-server half of the
          # flow (n8n ships RFC 7591 dynamic client registration, which
          # Authentik does not have).
          #
          # /mcp-oauth/authorize is deliberately NOT exempt. It is the one
          # browser step in the flow, so Authentik stays in front of it and
          # the human still signs in through Authentik before n8n asks for
          # consent. /rest/ stays behind Authentik as well.
          #
          # Remove this router if the MCP server is turned off on floo.
          n8n-mcp = {
            rule = "Host(`n8n.hogwarts.dev`) && (PathPrefix(`/mcp-server/`) || Path(`/mcp-oauth/register`) || Path(`/mcp-oauth/token`) || Path(`/mcp-oauth/revoke`) || PathPrefix(`/.well-known/oauth-authorization-server`) || PathPrefix(`/.well-known/oauth-protected-resource`))";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "n8n";
            priority = 30;
          };
          n8n = {
            rule = "Host(`n8n.hogwarts.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "n8n-auth"
            ];
            service = "n8n";
            priority = 10;
          };
        };
        services = {
          n8n.loadBalancer.servers = [
            { url = "http://floo.wildebeest-stargazer.ts.net:5678"; }
          ];
          n8n-authentik-outpost.loadBalancer.servers = [
            { url = "http://127.0.0.1:9000"; }
          ];
        };
      };
    };
  };

  # Honeydukes Mealie (meal planner) — proxied via Tailscale MagicDNS
  environment.etc."traefik/conf.d/mealie.toml" = {
    source = (pkgs.formats.toml { }).generate "mealie.toml" {
      http = {
        routers.mealie = {
          rule = "Host(`mealie.hogwarts.dev`)";
          entryPoints = [ "websecure" ];
          tls.certResolver = "cloudflare";
          middlewares = [ "hsts" ];
          service = "mealie";
        };
        services.mealie.loadBalancer.servers = [
          { url = "http://honeydukes.wildebeest-stargazer.ts.net:9925"; }
        ];
      };
    };
  };

  # Riddle CouchDB (Obsidian LiveSync) — proxied via Tailscale MagicDNS.
  #
  # No Authentik middleware, deliberately. The Obsidian LiveSync plugin speaks
  # CouchDB basic auth and cannot complete a forward-auth redirect, so an
  # Authentik middleware here would lock every client out. CouchDB's own
  # require_valid_user = true is the authentication.
  #
  # The DNS record is NOT Cloudflare-proxied, for the same reason as phial but
  # a different limit: the free plan caps a proxied request body at 100 MB, and
  # LiveSync sends a replication batch as one request. CouchDB on riddle is set
  # to max_http_request_size = 4 GiB, which only a direct record can deliver.
  #
  # DEPENDS ON RIDDLE BEING ON THE TAILNET. riddle was never run through
  # roles/tailscale, so this name does not resolve yet and the router answers
  # 502 until `ansible-playbook linux.yml -l riddle -t tailscale` has run.
  environment.etc."traefik/conf.d/obsdsync.toml" = {
    source = (pkgs.formats.toml { }).generate "obsdsync.toml" {
      http = {
        routers.obsdsync = {
          rule = "Host(`obsdsync.hogwarts.dev`)";
          entryPoints = [ "websecure" ];
          tls.certResolver = "cloudflare";
          middlewares = [ "hsts" ];
          service = "obsdsync";
        };
        services.obsdsync.loadBalancer.servers = [
          { url = "http://riddle.wildebeest-stargazer.ts.net:5984"; }
        ];
      };
    };
  };

  # Pince Koha (library ILS) — proxied via Tailscale MagicDNS.
  #
  # Two names, two ports, on purpose. Koha serves the public catalogue (OPAC)
  # and the staff client from the SAME Apache with vhosts split by port:
  # 80 is the OPAC, 8080 is staff. Only the staff name carries the Authentik
  # middleware, so the port split is what stops a forged Host header on the
  # public router from reaching the staff application.
  #
  # Koha builds absolute links from its OPACBaseURL and staffClientBaseURL
  # preferences, set in the web installer. They must be the https names below,
  # not the Tailscale names, or logins bounce back to plain http.
  environment.etc."traefik/conf.d/koha.toml" = {
    source = (pkgs.formats.toml { }).generate "koha.toml" {
      http = {
        middlewares.koha-auth.forwardAuth = {
          address = "http://127.0.0.1:9000/outpost.goauthentik.io/auth/traefik";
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
          trustForwardHeader = true;
        };
        routers = {
          koha-admin-outpost = {
            rule = "Host(`koha-admin.hogwarts.dev`) && PathPrefix(`/outpost.goauthentik.io`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "koha-authentik-outpost";
            priority = 20;
          };
          koha-admin = {
            rule = "Host(`koha-admin.hogwarts.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "koha-auth"
            ];
            service = "koha-admin";
            priority = 10;
          };
          # Public catalogue. No Authentik: a library catalogue that asks for
          # a login before it will show a book is not a catalogue.
          koha = {
            rule = "Host(`koha.hogwarts.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "koha";
          };
        };
        services = {
          koha.loadBalancer.servers = [
            { url = "http://pince.wildebeest-stargazer.ts.net:80"; }
          ];
          koha-admin.loadBalancer.servers = [
            { url = "http://pince.wildebeest-stargazer.ts.net:8080"; }
          ];
          koha-authentik-outpost.loadBalancer.servers = [
            { url = "http://127.0.0.1:9000"; }
          ];
        };
      };
    };
  };

  # tab.jaspermayone.com (Tabby on knut) was RETIRED on 2026-12-17: knut is
  # stopped and kept on pve01. Its route and middleware were removed here.

  # Radarr, Sonarr and Prowlarr on pensieve, behind Authentik with AD logins.
  # qBittorrent's web UI sits behind the same gate, but it KEEPS its own login:
  # its provider skips no path, and it is not set to bypass auth for any
  # subnet. alastor's requests reach it from ollivander's address, and a
  # bypass for that address would also open it to every tailnet device that
  # uses the route. So qBittorrent asks for two logins, like Tabby.
  #
  # Known limit: every request through the route reaches qBittorrent from
  # ollivander's address, and qBittorrent bans an address after repeated bad
  # logins. Five wrong passwords from any one of those clients lock everyone
  # out of qBittorrent through alastor for the ban time.
  #
  # The *arr apps cannot speak LDAP or OIDC. Each app is set to
  # AuthenticationMethod External, which turns its own login off, and this
  # forwardAuth is the only login left. Authentik checks the password against
  # hogwarts.internal through the LDAP source "hogwarts-ad", which syncs only
  # members of the AD group Media-Admins.
  #
  # Authentik side, made 2026-10-31 (nothing here creates it):
  #   Source      LDAP "hogwarts-ad", LDAPS to prongs and padfoot, CA keypair
  #               Hogwarts-Root-CA. See networking.hosts above for the names.
  #   Providers   "Provider for Radarr|Sonarr|Prowlarr", Proxy, mode
  #               "Forward auth (single application)", external host
  #               https://<app>.hogwarts.dev, unauthenticated paths ^/api/.*
  #               "Provider for qBittorrent", the same but with NO
  #               unauthenticated path: its /api/v2 is its login and control.
  #   Apps        radarr, sonarr, prowlarr, qbittorrent, each with a group
  #               binding to the Media-Admins group that the source syncs from
  #               AD, plus a user binding for the local account jsp (policy
  #               engine mode "any"), so jsp does not have to switch to
  #               mayonej. Decided 2026-10-31 over linking jsp to AD, which
  #               would hand the Authentik superuser account to AD.
  #   Outpost     all three are on the embedded outpost.
  #
  # ^/api/ skips the gate on purpose. Every *arr API call needs the app's
  # X-Api-Key, also with External auth, and phone apps and other *arr
  # instances cannot follow a browser sign-in.
  #
  # The backend is pensieve's LAN address over the 10.20.3.0/24 route that
  # ollivander advertises, not its tailnet name. pensieve's tailnet node is
  # tagged tag:vmix (seen 2026-10-31), and tag:vmix is fenced to remus. The
  # route needs its own grant in the tailnet policy (jaspermayone/infra).
  #
  # Bypass, stated plainly: with External auth the apps have NO login on their
  # own ports. Anything that reaches 10.20.3.21:30025, :30113 or :30050
  # directly skips Authentik. The UniFi rules block that across the gateway,
  # but nothing blocks a host in VLAN 20 itself, and nothing blocks a tailnet
  # member device that uses ollivander's route: the member grant in
  # the tailnet policy (jaspermayone/infra) covers 10.20.3.0/24 on every port.
  #
  # The key leaks too, and that outlives the access. Without a login,
  # http://<pensieve>:<port>/initialize.json returns the app's full apiKey,
  # and ^/api/ skips Authentik above. A key read once from the LAN or the
  # tailnet gives full control of that app from the internet, through
  # <app>.hogwarts.dev/api/, until the key is rotated. Prowlarr's key also
  # reaches the indexer credentials. Everything that can read it today is a
  # host or device of jsp's. Accepted 2026-12-17 over Forms login with
  # "Required: Enabled", which closes it at the cost of a second login.
  # Rotate the three keys (Settings > General) after any lab host or tailnet
  # device is compromised, then re-encrypt secrets/exportarr-<app>-key.age:
  # nymphadora's exporters read them.
  #
  # One gate middleware for the three apps. It is a copy of tabby-auth, not a
  # reference to it, so a change to Tabby cannot change these apps.
  environment.etc."traefik/conf.d/arr.toml" = {
    source =
      let
        apps = {
          radarr = 30025;
          sonarr = 30113;
          prowlarr = 30050;
          qbittorrent = 30024;
        };
        host = name: "Host(`${name}.hogwarts.dev`)";
        routersFor = name: {
          # The outpost's own callback. Must never be gated by the gate.
          "${name}-outpost" = {
            rule = "${host name} && PathPrefix(`/outpost.goauthentik.io`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "arr-authentik-outpost";
            priority = 30;
          };
          ${name} = {
            rule = host name;
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "arr-strip-forwarded"
              "arr-auth"
            ];
            service = name;
            priority = 10;
          };
        };
      in
      (pkgs.formats.toml { }).generate "arr.toml" {
        http = {
          # websecure trusts X-Forwarded-* from the Cloudflare ranges, and
          # Cloudflare passes a header that a client sets. arr-auth has
          # trustForwardHeader, so a client-set X-Forwarded-Uri: /api/x on a
          # request for /initialize.json would match the ^/api/ skip in
          # Authentik while Traefik sends the real path to the app. Deleting
          # the three headers here makes forwardAuth build them from the real
          # request. An empty value deletes a header in Traefik.
          middlewares.arr-strip-forwarded.headers.customRequestHeaders = {
            X-Forwarded-Uri = "";
            X-Forwarded-Method = "";
            X-Forwarded-Host = "";
          };
          middlewares.arr-auth.forwardAuth = {
            address = "http://127.0.0.1:9000/outpost.goauthentik.io/auth/traefik";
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
            trustForwardHeader = true;
          };
          routers = lib.foldl' (acc: name: acc // routersFor name) { } (lib.attrNames apps);
          services =
            lib.mapAttrs (_: port: {
              loadBalancer.servers = [ { url = "http://10.20.3.21:${toString port}"; } ];
            }) apps
            // {
              arr-authentik-outpost.loadBalancer.servers = [
                { url = "http://127.0.0.1:9000"; }
              ];
            };
        };
      };
  };

  # Mad River Mentoring — proxied to dedicated Proxmox VMs via Tailscale MagicDNS
  environment.etc."traefik/conf.d/madrivermentoring.toml" = {
    source = (pkgs.formats.toml { }).generate "madrivermentoring.toml" {
      http = {
        routers = {
          mrm-staging = {
            rule = "Host(`sandbox.madrivermentoring.com`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "mrm-staging";
          };
          mrm-prod = {
            rule = "Host(`madrivermentoring.com`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "mrm-prod";
          };
        };
        services = {
          mrm-staging.loadBalancer.servers = [
            { url = "http://mrm-staging.wildebeest-stargazer.ts.net:3000"; }
          ];
          mrm-prod.loadBalancer.servers = [
            { url = "http://mrm-prod.wildebeest-stargazer.ts.net:3000"; }
          ];
        };
      };
    };
  };

  # Obscurus Excalidraw — proxied via Tailscale MagicDNS, protected by Authentik
  # Main app (port 3000) and excalidraw-room collaboration server (port 3002, /socket.io path)
  environment.etc."traefik/conf.d/obscurus.toml" = {
    source = (pkgs.formats.toml { }).generate "obscurus.toml" {
      http = {
        middlewares.obscurus-auth.forwardAuth = {
          address = "http://127.0.0.1:9000/outpost.goauthentik.io/auth/traefik";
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
          trustForwardHeader = true;
        };
        routers = {
          obscurus-outpost = {
            rule = "Host(`obscurus.hogwarts.dev`) && PathPrefix(`/outpost.goauthentik.io`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [ "hsts" ];
            service = "obscurus-authentik-outpost";
            priority = 30;
          };
          obscurus-room = {
            rule = "Host(`obscurus.hogwarts.dev`) && PathPrefix(`/socket.io`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "obscurus-auth"
            ];
            service = "obscurus-room";
            priority = 20;
          };
          obscurus = {
            rule = "Host(`obscurus.hogwarts.dev`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "obscurus-auth"
            ];
            service = "obscurus";
            priority = 10;
          };
        };
        services = {
          obscurus.loadBalancer.servers = [
            { url = "http://obscurus.wildebeest-stargazer.ts.net:3000"; }
          ];
          obscurus-room.loadBalancer.servers = [
            { url = "http://obscurus.wildebeest-stargazer.ts.net:3002"; }
          ];
          obscurus-authentik-outpost.loadBalancer.servers = [
            { url = "http://127.0.0.1:9000"; }
          ];
        };
      };
    };
  };

  # ── witmc.hogwarts.dev — Minecraft (raw TCP 25565) ───────────────────────────
  # Traefik cannot carry this. Minecraft is not HTTP, and Traefik here runs as a
  # Docker Compose stack whose published ports live in nix/modules/services/traefik, so a TCP
  # entryPoint would mean editing the container definition as well. A socket-
  # activated proxy is self-contained and needs nothing outside this file.
  #
  # The Cloudflare record for witmc.hogwarts.dev is deliberately grey-cloud.
  # The Cloudflare proxy only carries HTTP, so an orange-cloud record would
  # publish a name that never answers on 25565.
  #
  # wit-mc joined the tailnet on 2026-08-23 (ansible-playbook linux.yml -l
  # wit-mc, roles/tailscale). Confirmed on the host itself:
  #     DNSName: wit-mc.wildebeest-stargazer.ts.net.  Online: True
  # It listens on 25565 and answers on the LAN at 10.10.3.100.
  systemd.sockets.minecraft-witmc = {
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "25565" ];
  };
  systemd.services.minecraft-witmc = {
    description = "TCP proxy for witmc.hogwarts.dev to wit-mc over Tailscale";
    requires = [ "minecraft-witmc.socket" ];
    after = [
      "minecraft-witmc.socket"
      "tailscaled.service"
    ];
    serviceConfig = {
      # Accept=no (the default) hands the LISTENING socket to the proxy, so one
      # process serves every connection. With Accept=yes systemd would fork a
      # unit per connection, which a Minecraft server does not want.
      ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd wit-mc.wildebeest-stargazer.ts.net:25565";
      DynamicUser = true;
      # The proxy needs no filesystem and no privilege beyond the passed socket.
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      NoNewPrivileges = true;
    };
  };

  networking.firewall.allowedTCPPorts = [
    80
    443
    2222 # knot SSH
    6697 # soju IRC (TLS)
    25565 # Minecraft, proxied to wit-mc over Tailscale
  ];
  networking.firewall.allowedUDPPorts = [ 443 ]; # HTTP/3 (QUIC)

  # No system.autoUpgrade here. This host never builds (nix.settings.max-jobs
  # = 0 above), so the 04:00 run failed each time `main` had a change that was
  # not deployed yet: 15 of 20 nights to 2026-12-24 (#118). Deploy from remus.

  # Pinned so a fetch from GitHub can never be answered by an unverified key.
  # Value is GitHub's published Ed25519 host key (api.github.com/meta).
  programs.ssh.knownHosts."github.com".publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
}
