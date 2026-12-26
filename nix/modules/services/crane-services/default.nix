# crane services — Docker Compose stack for cranebrowser backend
#
# Clones cranebrowser/services from GitHub using a PAT via a systemd service
# (after network is up), then runs the compose stack. This avoids bundling
# the private repo into the flake closure.
#
# When behindProxy = true (e.g. on alastor where Traefik already owns 80/443):
# - nginx and acme.sh containers are disabled via compose.override.yml
# - ubo_proxy and ext_proxy are exposed on localhost ports for Traefik to reach
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.crane.services;

  envVars = lib.concatLines (
    lib.filter (s: s != "") [
      "SERVICES_HOSTNAME=${cfg.hostname}"
      "PROXY_BASE_URL=${cfg.proxyBaseUrl}"
      "UBO_PROXY_BASE_URL=${cfg.uboProxyBaseUrl}"
      (lib.optionalString (cfg.uboAssetsJsonUrl != null) "UBO_ASSETS_JSON_URL=${cfg.uboAssetsJsonUrl}")
      (lib.optionalString (
        cfg.uboAssetsJsonSha256 != null
      ) "UBO_ASSETS_JSON_SHA256=${cfg.uboAssetsJsonSha256}")
    ]
  );

  # compose.override.yml written when behindProxy = true.
  # Disables nginx + acme.sh (Caddy handles TLS and routing),
  # and exposes the internal services on localhost ports for Caddy.
  composeOverride = ''
    services:
      nginx:
        profiles: ["disabled"]
      acme.sh:
        profiles: ["disabled"]
      ubo_proxy:
        ports:
          - "127.0.0.1:9001:8000"
      ext_proxy:
        ports:
          - "127.0.0.1:9002:8000"
      ext_proxy_2:
        ports:
          - "127.0.0.1:9003:8000"
      accounts:
        ports:
          - "127.0.0.1:9004:8000"
      memory:
        ports:
          - "127.0.0.1:9005:8000"
  '';

in
{
  options.crane.services = {
    enable = lib.mkEnableOption "crane services (Docker Compose stack)";

    hostname = lib.mkOption {
      type = lib.types.str;
      example = "services.cranebrowser.com";
      description = "Public hostname (SERVICES_HOSTNAME).";
    };

    proxyBaseUrl = lib.mkOption {
      type = lib.types.str;
      example = "https://services.cranebrowser.com/ext";
      description = "Base URL for ext_proxy (PROXY_BASE_URL).";
    };

    uboProxyBaseUrl = lib.mkOption {
      type = lib.types.str;
      example = "https://services.cranebrowser.com/ubo/";
      description = "Base URL for ubo_proxy (UBO_PROXY_BASE_URL).";
    };

    uboAssetsJsonUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Override URL for assets.json (UBO_ASSETS_JSON_URL). Optional.";
    };

    uboAssetsJsonSha256 = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "SHA-256 of a custom assets.json (UBO_ASSETS_JSON_SHA256). Optional.";
    };

    repoTokenFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        Path to a file containing a GitHub PAT with read access to
        cranebrowser/services. Used to clone/pull the repo at activation time.
        Use an agenix secret: config.age.secrets.crane-services-token.path
      '';
    };

    hmacSecretFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        Path to a file containing the raw HMAC_SECRET value for ext_proxy.
        Use an agenix secret: config.age.secrets.crane-services-hmac.path
      '';
    };

    jwtSecretFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        Path to a file containing the raw JWT_SECRET value for the accounts and memory services.
        Generate with: openssl rand -base64 32
        Use an agenix secret: config.age.secrets.crane-services-jwt.path
      '';
    };

    behindProxy = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Run without nginx/acme.sh and expose internal services on localhost
        ports instead. Use this when an external reverse proxy (e.g. Traefik)
        already owns ports 80/443 and handles TLS.

        Ports exposed on localhost:
          9001 — ubo_proxy
          9002 — ext_proxy
          9003 — ext_proxy_2 (backup)
          9004 — accounts
          9005 — memory
      '';
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Open ports 80 and 443 in the firewall. Set false when behindProxy = true.";
    };
  };

  config = lib.mkIf cfg.enable {

    # ── Docker ────────────────────────────────────────────────────────────────
    virtualisation.docker = {
      enable = true;
      daemon.settings.ipv6 = true;
    };

    environment.systemPackages = [ pkgs.docker-compose ];

    # ── Directory layout ──────────────────────────────────────────────────────
    systemd.tmpfiles.rules = [
      "d /opt/crane-services                  0755 root root -"
      "d /opt/crane-services/private          0750 root root -"
      "d /opt/crane-services/private/certs    0750 root root -"
      "d /opt/crane-services/private/acme-tmp 0755 root root -"
    ];

    # ── Config files (activation — no network needed) ─────────────────────────
    system.activationScripts.crane-services-config = {
      deps = [
        "agenix"
        "users"
        "groups"
      ];
      text = ''
        set -euo pipefail

        WORK_DIR="/opt/crane-services"

        echo "[crane-services] writing .env..."
        HMAC_SECRET=$(cat "${cfg.hmacSecretFile}")
        JWT_SECRET=$(cat "${cfg.jwtSecretFile}")
        printf '%s\nHMAC_SECRET=%s\nJWT_SECRET=%s\n' \
          ${lib.escapeShellArg envVars} \
          "$HMAC_SECRET" \
          "$JWT_SECRET" \
          > "$WORK_DIR/.env"
        chmod 600 "$WORK_DIR/.env"

        ${lib.optionalString cfg.behindProxy ''
            echo "[crane-services] writing compose.override.yml (behind-proxy mode)..."
            cat > "$WORK_DIR/compose.override.yml" <<'EOF'
          ${composeOverride}
          EOF
        ''}
      '';
    };

    # ── Source sync (systemd — runs after network is up) ───────────────────────
    systemd.services.crane-services-sync = {
      description = "Clone/pull crane-services source from GitHub";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      before = [ "crane-services.service" ];
      requiredBy = [ "crane-services.service" ];

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };

      script = ''
        set -euo pipefail

        TOKEN=$(cat "${cfg.repoTokenFile}")
        REPO_URL="https://x-access-token:$TOKEN@github.com/cranebrowser/services.git"
        WORK_DIR="/opt/crane-services"

        if [ -d "$WORK_DIR/.git" ]; then
          echo "[crane-services] pulling latest source..."
          ${pkgs.git}/bin/git -C "$WORK_DIR" remote set-url origin "$REPO_URL"
          ${pkgs.git}/bin/git -C "$WORK_DIR" pull --ff-only
        else
          echo "[crane-services] cloning cranebrowser/services..."
          ${pkgs.git}/bin/git clone "$REPO_URL" "$WORK_DIR"
        fi
      '';
    };

    # ── Systemd service ───────────────────────────────────────────────────────
    systemd.services.crane-services = {
      description = "Crane services (Docker Compose)";
      after = [
        "docker.service"
        "network-online.target"
      ];
      wants = [ "network-online.target" ];
      requires = [ "docker.service" ];
      wantedBy = [ "multi-user.target" ];

      restartTriggers = [
        cfg.hostname
        cfg.proxyBaseUrl
        cfg.uboProxyBaseUrl
        (builtins.toJSON cfg.behindProxy)
      ];

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        WorkingDirectory = "/opt/crane-services";
        ExecStart = "${pkgs.docker-compose}/bin/docker-compose up --build -d";
        ExecStop = "${pkgs.docker-compose}/bin/docker-compose down";
        TimeoutStartSec = "10min";
      };
    };

    # ── Daily rebuild timer ───────────────────────────────────────────────────
    systemd.services.crane-services-rebuild = {
      description = "Crane services daily rebuild";
      after = [ "crane-services.service" ];
      requires = [ "crane-services.service" ];
      serviceConfig = {
        Type = "oneshot";
        WorkingDirectory = "/opt/crane-services";
        ExecStart = "${pkgs.docker-compose}/bin/docker-compose up --build -d";
        TimeoutStartSec = "10min";
      };
    };

    systemd.timers.crane-services-rebuild = {
      description = "Daily crane services rebuild";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "05:00";
        Persistent = true;
      };
    };

    # ── Firewall ──────────────────────────────────────────────────────────────
    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts = [
        80
        443
      ];
      allowedUDPPorts = [ 443 ];
    };
  };
}
