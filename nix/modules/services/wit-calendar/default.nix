# nix/modules/services/wit-calendar/default.nix
# WIT Coding Club calendar backend — Rails app + Postgres + Redis as Docker
# containers on a dedicated network, proxied by Traefik.
#
# CI deploys happen without nixos-rebuild:
#   1. CI builds and pushes a new image to ghcr.io
#   2. CI SSHes as wit-calendar-deploy and runs:
#        sudo wit-calendar-deploy ghcr.io/witcodingclub/calendar-backend:<sha>
#
# The web app runs in one of two slots, wit-calendar-web@a and
# wit-calendar-web@b. Each slot is one container on its own loopback port, and
# Traefik lists both ports with a health check on /up. A deploy starts the idle
# slot with the new image, waits until it answers /up, and only then stops the
# old slot. The site keeps serving during the swap. The new slot runs
# `rails db:prepare` before it starts, while the old slot still serves, so a
# migration must be safe to run next to the old code (the backend enforces
# this with strong_migrations).
#
# First-time data setup (fresh DB — the old Kamal data is intentionally NOT
# migrated; use the import scripts in the backend repo instead):
#   After nixos-rebuild switch, the web service auto-runs `rails db:prepare`
#   to create and migrate all four databases (primary, cache, queue, cable).
#   Then run the import scripts against the old dump.
#
# Env file (wit-calendar-env.age) must contain:
#   RAILS_MASTER_KEY=...
#   CALENDAR_DATABASE_PASSWORD=...   # used by Rails
#   POSTGRES_PASSWORD=...            # same value — used by postgres container init
#   RESEND_API_KEY=re_...            # Rails SMTP password for smtp.resend.com
#
# Outgoing mail:
#   Rails sends through Resend over SMTP. The API key is the SMTP password and
#   the user name is the literal string "resend", which the app hardcodes.
#   The sender domain is send.witcc.dev, verified in Resend, with its MX, SPF
#   and DKIM records in Cloudflare. Without RESEND_API_KEY the app still boots,
#   but every delivery fails SMTP auth and the mail jobs retry.
#   Check it with: curl -s https://server-calendar.witcc.dev/healthchecks/action_mailer
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atelier.services.wit-calendar;
  network = "wit-calendar";

  # Where each slot's container publishes its exporter, on loopback. The socket
  # proxy below carries the active slot's port to cfg.metricsPort on the
  # tailnet. The deploy script writes the active port to metricsPortFile.
  metricsLoopbackPorts = {
    a = 19394;
    b = 19395;
  };
  metricsPortFile = "/run/wit-calendar-metrics-port";

  # Shell lines that map a slot name ($SLOT) to its ports. Shared by the unit
  # scripts and the deploy script.
  slotPorts = ''
    case "$SLOT" in
      a) PORT=${toString cfg.port}; METRICS_PORT=${toString metricsLoopbackPorts.a} ;;
      b) PORT=${toString cfg.altPort}; METRICS_PORT=${toString metricsLoopbackPorts.b} ;;
      *) echo "unknown slot: $SLOT" >&2; exit 1 ;;
    esac
  '';

  # The one command the CI deploy user may run. It swaps slots as the header
  # comment describes. Any failure leaves the old slot serving.
  deployScript = pkgs.writeShellApplication {
    name = "wit-calendar-deploy";
    runtimeInputs = [
      pkgs.docker
      pkgs.curl
      pkgs.systemd
      pkgs.coreutils
    ];
    text = ''
      IMAGE="''${1:-}"
      if ! [[ "$IMAGE" =~ ^ghcr\.io/witcodingclub/calendar-backend:[A-Za-z0-9._-]+$ ]]; then
        echo "usage: wit-calendar-deploy ghcr.io/witcodingclub/calendar-backend:<tag>" >&2
        exit 2
      fi

      ports_for() {
        local SLOT="$1" PORT METRICS_PORT
        ${slotPorts}
        echo "$PORT $METRICS_PORT"
      }

      # Silent: a refused connection while the slot boots is expected.
      healthy() {
        curl -fs -o /dev/null --max-time 5 "http://127.0.0.1:$1/up"
      }

      # Traefik sends traffic to every slot that answers /up, so only the slot
      # with the new image may stay up.
      stop_other_slots() {
        local slot
        for slot in a b; do
          if [ "$slot" != "$1" ] && systemctl is-active --quiet "wit-calendar-web@$slot"; then
            echo "Stopping slot $slot"
            systemctl stop "wit-calendar-web@$slot"
          fi
        done
      }

      # Both slots can be active, for example after a switch started slot a
      # while slot b served. Then the last one counts as active.
      active=""
      for slot in a b; do
        if systemctl is-active --quiet "wit-calendar-web@$slot"; then
          active="$slot"
        fi
      done

      if [ -n "$active" ]; then
        read -r active_port _ <<< "$(ports_for "$active")"
        running=$(docker inspect -f '{{.Config.Image}}' "wit-calendar-web-$active" 2>/dev/null || true)
        if [ "$running" = "$IMAGE" ] && healthy "$active_port"; then
          echo "Slot $active already runs $IMAGE and answers /up."
          stop_other_slots "$active"
          exit 0
        fi
      fi

      case "$active" in
        a) next=b ;;
        *) next=a ;;
      esac
      read -r next_port next_metrics_port <<< "$(ports_for "$next")"

      echo "$IMAGE" > /var/lib/wit-calendar/image-ref
      echo "Starting slot $next with $IMAGE (active slot: ''${active:-none})"
      # restart, not start: start does nothing when the slot already runs, and
      # the slot would keep its old image.
      systemctl restart "wit-calendar-web@$next"

      deadline=$((SECONDS + 180))
      until healthy "$next_port"; do
        if ! systemctl is-active --quiet "wit-calendar-web@$next"; then
          echo "Slot $next stopped before it answered /up. Slot ''${active:-none} keeps serving." >&2
          exit 1
        fi
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "Slot $next did not answer /up within 3 minutes. Stopping it. Slot ''${active:-none} keeps serving." >&2
          systemctl stop "wit-calendar-web@$next" || true
          exit 1
        fi
        sleep 2
      done
      echo "Slot $next answers /up."

      ${lib.optionalString (cfg.metricsPort != null) ''
        echo "$next_metrics_port" > ${metricsPortFile}
        systemctl try-restart wit-calendar-metrics.service || true
      ''}

      stop_other_slots "$next"
      echo "Deployed $IMAGE to slot $next."
    '';
  };

  # The backend needs the pgvector extension (calendar-backend#639). The
  # official postgres images do not include it, and the pgvector images are
  # Debian based. The data directory was made by the alpine (musl) image, so a
  # Debian (glibc) image could change text sort order and break indexes. Build
  # pgvector on top of the same alpine image instead.
  pgvectorVersion = "0.8.0";
  dbImage = "wit-calendar-postgres:17-alpine-pgvector-${pgvectorVersion}";
  dbDockerfile = pkgs.writeText "wit-calendar-postgres.Dockerfile" ''
    FROM postgres:17-alpine
    RUN apk add --no-cache --virtual .pgvector-build build-base \
      && cd /tmp \
      && wget -q -O pgvector.tar.gz https://github.com/pgvector/pgvector/archive/refs/tags/v${pgvectorVersion}.tar.gz \
      && tar xzf pgvector.tar.gz \
      && cd pgvector-${pgvectorVersion} \
      && make with_llvm=no OPTFLAGS="" \
      && make with_llvm=no install \
      && cd / && rm -rf /tmp/pgvector* \
      && apk del .pgvector-build
  '';
in
{
  options.atelier.services.wit-calendar = {
    enable = lib.mkEnableOption "WIT Calendar backend";

    hostname = lib.mkOption {
      type = lib.types.str;
      default = "server-calendar.witcc.dev";
      description = "Public hostname Traefik routes to this service.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 3002;
      description = "Host port slot a of the web container binds to (loopback only).";
    };

    altPort = lib.mkOption {
      type = lib.types.port;
      default = 3012;
      description = ''
        Host port slot b of the web container binds to (loopback only). A
        deploy starts the idle slot on this port while the other slot still
        serves on `port`.
      '';
    };

    metricsPort = lib.mkOption {
      type = lib.types.nullOr lib.types.port;
      default = null;
      example = 9394;
      description = ''
        Tailnet port for the Prometheus exporter in the web container
        (calendar-backend docs/metrics.md). null turns the exporter off.

        The container publishes the exporter on loopback only. A socket proxy
        carries it to this port, and the firewall opens the port on tailscale0
        alone. Do not publish it with Docker instead: Docker's port rules skip
        the NixOS firewall and would put the metrics on the internet.
      '';
    };

    image = lib.mkOption {
      type = lib.types.str;
      example = "ghcr.io/witcodingclub/calendar-backend:main";
      description = ''
        Default Docker image for the web container. CI overrides this at
        deploy time with: sudo wit-calendar-deploy <image>
        That command writes the ref to /var/lib/wit-calendar/image-ref, and
        each slot reads that file first; this value is the fallback.
      '';
    };

    environmentFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        Path to an env file (e.g. an agenix secret) containing:
          RAILS_MASTER_KEY=...
          CALENDAR_DATABASE_PASSWORD=...   (Rails DB password)
          POSTGRES_PASSWORD=...            (same value — postgres container init)
          RESEND_API_KEY=re_...            (SMTP password for outgoing mail)

        Extension sign-in (calendar-backend#493). The extension runs the PKCE
        flow only as far as the authorization code, because Google wants a
        client_secret for this client and a published extension cannot keep one.
        The backend finishes the exchange, so the secret lives here:
          GOOGLE_EXTENSION_CLIENT_ID=...apps.googleusercontent.com
          GOOGLE_EXTENSION_CLIENT_SECRET=...
          GOOGLE_OAUTH_CLIENT_IDS=...      (comma separated; audience allowlist.
                                            Append the extension client, keep
                                            the existing one.)

        Passkeys. Website origins only — never a chrome-extension:// or
        moz-extension:// origin, which change per build and per install:
          WEBAUTHN_RP_ID=calendar.witcc.dev
          WEBAUTHN_ORIGINS=https://calendar.witcc.dev
        Changing WEBAUTHN_RP_ID after launch invalidates every passkey already
        registered.
      '';
    };

    environmentFileSource = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = lib.literalExpression "config.age.secrets.wit-calendar-env.file";
      description = ''
        The encrypted source of environmentFile (the .age file). The web
        service restarts when the content of this file changes. environmentFile itself is a
        fixed runtime path such as /run/agenix/wit-calendar-env, so a change to
        the secret alone does not change the unit, and the container keeps the
        old values until someone restarts it by hand.
      '';
    };

    registryCredentialsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Optional path to a file containing a GitHub PAT with packages:read,
        used to authenticate docker pull from ghcr.io. Not needed if the
        package is public.
      '';
    };

    deployAuthorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        SSH public keys for the wit-calendar-deploy CI user.
        That user may only: sudo wit-calendar-deploy <image>
      '';
    };
  };

  config = lib.mkIf cfg.enable {

    # ── CI deploy user ────────────────────────────────────────────────────────
    users.users.wit-calendar-deploy = lib.mkIf (cfg.deployAuthorizedKeys != [ ]) {
      isNormalUser = true;
      group = "users";
      shell = pkgs.bash;
      openssh.authorizedKeys.keys = cfg.deployAuthorizedKeys;
    };

    environment.systemPackages = [ deployScript ];

    security.sudo.extraRules = lib.mkIf (cfg.deployAuthorizedKeys != [ ]) [
      {
        users = [ "wit-calendar-deploy" ];
        commands = [
          {
            # The script checks its one argument against a strict pattern.
            command = "/run/current-system/sw/bin/wit-calendar-deploy *";
            options = [ "NOPASSWD" ];
          }
        ];
      }
    ];

    # ── State files ───────────────────────────────────────────────────────────
    # image-ref is written by the CI deploy user, so it must be owned by them.
    systemd.tmpfiles.rules = lib.mkIf (cfg.deployAuthorizedKeys != [ ]) [
      "f /var/lib/wit-calendar/image-ref 0644 wit-calendar-deploy users -"
      # z adjusts ownership even if the file already existed (f only creates)
      "z /var/lib/wit-calendar/image-ref 0644 wit-calendar-deploy users -"
    ];

    # ── Docker network ────────────────────────────────────────────────────────
    systemd.services.wit-calendar-network = {
      description = "Create wit-calendar Docker network";
      after = [ "docker.service" ];
      requires = [ "docker.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        StateDirectory = "wit-calendar wit-calendar/db wit-calendar/redis";
        StateDirectoryMode = "0755";
        ExecStart = pkgs.writeShellScript "wit-calendar-network-create" ''
          ${pkgs.docker}/bin/docker network inspect ${network} >/dev/null 2>&1 || \
            ${pkgs.docker}/bin/docker network create ${network}
        '';
      };
    };

    # ── Redis ─────────────────────────────────────────────────────────────────
    systemd.services.wit-calendar-redis = {
      description = "WIT Calendar Redis";
      after = [
        "docker.service"
        "wit-calendar-network.service"
      ];
      requires = [
        "docker.service"
        "wit-calendar-network.service"
      ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStartPre = [
          "-${pkgs.docker}/bin/docker stop wit-calendar-redis"
          "-${pkgs.docker}/bin/docker rm wit-calendar-redis"
          "${pkgs.docker}/bin/docker pull redis:7-alpine"
        ];
        ExecStart = ''
          ${pkgs.docker}/bin/docker run \
            --name wit-calendar-redis \
            --network ${network} \
            --volume /var/lib/wit-calendar/redis:/data \
            --restart no \
            redis:7-alpine
        '';
        ExecStop = "${pkgs.docker}/bin/docker stop wit-calendar-redis";
        Restart = "on-failure";
        RestartSec = "5s";
        StandardOutput = "journal";
        StandardError = "journal";
        SyslogIdentifier = "wit-calendar-redis";
      };
    };

    # ── PostgreSQL ────────────────────────────────────────────────────────────
    systemd.services.wit-calendar-db = {
      description = "WIT Calendar PostgreSQL";
      after = [
        "docker.service"
        "wit-calendar-network.service"
      ];
      requires = [
        "docker.service"
        "wit-calendar-network.service"
      ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStartPre = [
          "-${pkgs.docker}/bin/docker stop wit-calendar-db"
          "-${pkgs.docker}/bin/docker rm wit-calendar-db"
          # --pull refreshes the alpine base. The pgvector layer is cached
          # until the base or the Dockerfile changes.
          "${pkgs.docker}/bin/docker build --pull --tag ${dbImage} --file ${dbDockerfile} /var/empty"
        ];
        # The -c flags after the image go to postgres. PgHero's query stats
        # (calendar-backend#573) read pg_stat_statements, which returns no rows
        # unless the library loads at server start. The backend migration
        # creates the extension; this only preloads it. A change here restarts
        # the db container once.
        ExecStart = ''
          ${pkgs.docker}/bin/docker run \
            --name wit-calendar-db \
            --network ${network} \
            --env-file ${cfg.environmentFile} \
            --env POSTGRES_USER=calendar \
            --env POSTGRES_DB=calendar_production \
            --volume /var/lib/wit-calendar/db:/var/lib/postgresql/data \
            --restart no \
            ${dbImage} \
            -c shared_preload_libraries=pg_stat_statements \
            -c pg_stat_statements.track=all
        '';
        ExecStop = "${pkgs.docker}/bin/docker stop wit-calendar-db";
        Restart = "on-failure";
        RestartSec = "10s";
        StandardOutput = "journal";
        StandardError = "journal";
        SyslogIdentifier = "wit-calendar-db";
      };
    };

    # ── Web (Rails via Thruster), two slots ───────────────────────────────────
    # wit-calendar-web@a and wit-calendar-web@b. Slot a starts at boot. The
    # deploy script starts the other slot and stops the old one. Both slots run
    # Solid Queue inside Puma, so two workers run during a swap; Solid Queue
    # locks jobs and recurring tasks in the database, so that is safe.
    systemd.targets.multi-user.wants = [ "wit-calendar-web@a.service" ];

    systemd.services."wit-calendar-web@" = {
      description = "WIT Calendar web (slot %i)";
      after = [
        "docker.service"
        "wit-calendar-network.service"
        "wit-calendar-db.service"
        "wit-calendar-redis.service"
      ];
      requires = [
        "docker.service"
        "wit-calendar-network.service"
        "wit-calendar-db.service"
        "wit-calendar-redis.service"
      ];

      # Restart on a secret change. switch-to-configuration runs the activation
      # script (agenix decrypts here) before it restarts changed units, so the
      # new container reads the new env file. The db service is left out on
      # purpose: postgres reads POSTGRES_PASSWORD only on first init.
      #
      # Hash the ciphertext rather than use the path. In a flake the path sits
      # inside the whole source tree's store path, which changes on every infra
      # commit and would restart the app on every deploy.
      restartTriggers = lib.optional (cfg.environmentFileSource != null) (
        builtins.hashFile "sha256" cfg.environmentFileSource
      );

      serviceConfig = {
        Type = "simple";

        ExecStartPre = [
          # Resolve the image: file written by CI takes precedence over Nix default.
          (pkgs.writeShellScript "wit-calendar-resolve-image" ''
            IMAGE_FILE="/var/lib/wit-calendar/image-ref"
            IMAGE="${cfg.image}"
            if [ -f "$IMAGE_FILE" ]; then
              IMAGE=$(cat "$IMAGE_FILE")
            else
              echo "$IMAGE" > "$IMAGE_FILE"
            fi
            echo "$IMAGE" > /run/wit-calendar-image
          '')

          # Optionally log in to ghcr.io before pulling.
          (pkgs.writeShellScript "wit-calendar-registry-login" ''
            ${lib.optionalString (cfg.registryCredentialsFile != null) ''
              ${pkgs.docker}/bin/docker login ghcr.io \
                --username witcodingclub \
                --password-stdin < ${cfg.registryCredentialsFile}
            ''}
            IMAGE=$(cat /run/wit-calendar-image)
            ${pkgs.docker}/bin/docker pull "$IMAGE"
          '')

          "-${pkgs.docker}/bin/docker stop wit-calendar-web-%i"
          "-${pkgs.docker}/bin/docker rm wit-calendar-web-%i"

          # Wait for postgres then run db:prepare (create + migrate, idempotent).
          # The other slot may still serve while this runs.
          (pkgs.writeShellScript "wit-calendar-db-prepare" ''
            set -e
            IMAGE=$(cat /run/wit-calendar-image)
            echo "Waiting for postgres..."
            until ${pkgs.docker}/bin/docker exec wit-calendar-db \
                pg_isready -U calendar -d calendar_production -h localhost -q; do
              sleep 2
            done
            echo "Running db:prepare..."
            ${pkgs.docker}/bin/docker run --rm \
              --network ${network} \
              --env-file ${cfg.environmentFile} \
              --env RAILS_ENV=production \
              --env PGHOST=wit-calendar-db \
              --env PGPORT=5432 \
              "$IMAGE" \
              bin/rails db:prepare
          '')
        ];

        ExecStart = "${pkgs.writeShellScript "wit-calendar-web-start" ''
          SLOT="$1"
          ${slotPorts}
          IMAGE=$(cat /run/wit-calendar-image)
          exec ${pkgs.docker}/bin/docker run \
            --name "wit-calendar-web-$SLOT" \
            --network ${network} \
            --publish "127.0.0.1:$PORT:3000" \
            ${
              lib.optionalString (
                cfg.metricsPort != null
              ) "--publish \"127.0.0.1:$METRICS_PORT:9394\" --env PROMETHEUS_EXPORTER_PORT=9394"
            } \
            --env-file ${cfg.environmentFile} \
            --env RAILS_ENV=production \
            --env PGHOST=wit-calendar-db \
            --env PGPORT=5432 \
            --env REDIS_URL=redis://wit-calendar-redis:6379/0 \
            --env SOLID_QUEUE_IN_PUMA=true \
            --env RAILS_LOG_TO_STDOUT=true \
            --volume wit_calendar_backend_storage:/rails/storage \
            --restart no \
            "$IMAGE"
        ''} %i";

        # Puma finishes open requests and Solid Queue finishes running jobs
        # before the container exits. Give them more than Docker's 10 seconds.
        ExecStop = "${pkgs.docker}/bin/docker stop --time 30 wit-calendar-web-%i";
        TimeoutStopSec = "45s";
        # docker run exits with 143 when docker stop sends SIGTERM. Without
        # this, a slot that a deploy stopped shows as failed.
        SuccessExitStatus = "143";
        Restart = "on-failure";
        RestartSec = "10s";
        StandardOutput = "journal";
        StandardError = "journal";
        SyslogIdentifier = "wit-calendar-web";
      };
    };

    # ── Prometheus exporter, for nymphadora over the tailnet ─────────────────
    # The socket listens on every interface, but the firewall opens the port
    # on tailscale0 only. the tailnet policy (jaspermayone/infra) grants tag:app -> tag:ingress
    # on this port.
    systemd.sockets.wit-calendar-metrics = lib.mkIf (cfg.metricsPort != null) {
      wantedBy = [ "sockets.target" ];
      listenStreams = [ (toString cfg.metricsPort) ];
    };
    systemd.services.wit-calendar-metrics = lib.mkIf (cfg.metricsPort != null) {
      description = "TCP proxy from the tailnet to the WIT Calendar Prometheus exporter";
      requires = [ "wit-calendar-metrics.socket" ];
      after = [ "wit-calendar-metrics.socket" ];
      serviceConfig = {
        # The proxy targets the active slot's port. The deploy script writes
        # the port file and restarts this service after each swap. Without the
        # file (first boot), slot a is active. exec keeps the pid, so the
        # socket-activation fds reach systemd-socket-proxyd.
        ExecStart = pkgs.writeShellScript "wit-calendar-metrics-proxy" ''
          PORT=${toString metricsLoopbackPorts.a}
          if [ -r ${metricsPortFile} ]; then
            PORT=$(cat ${metricsPortFile})
          fi
          exec ${pkgs.systemd}/lib/systemd/systemd-socket-proxyd "127.0.0.1:$PORT"
        '';
        DynamicUser = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        NoNewPrivileges = true;
      };
    };
    networking.firewall.interfaces.tailscale0.allowedTCPPorts = lib.mkIf (cfg.metricsPort != null) [
      cfg.metricsPort
    ];

    # ── Traefik ───────────────────────────────────────────────────────────────
    environment.etc."traefik/conf.d/wit-calendar.toml" = {
      source = (pkgs.formats.toml { }).generate "wit-calendar.toml" {
        http = {
          routers.wit-calendar = {
            rule = "Host(`${cfg.hostname}`)";
            entryPoints = [ "websecure" ];
            tls.certResolver = "cloudflare";
            middlewares = [
              "hsts"
              "wit-calendar-retry"
            ];
            service = "wit-calendar";
          };
          # A request that reaches a slot in the moment it stops gets a
          # connection error before the app reads it. One retry sends it to
          # the other slot.
          middlewares.wit-calendar-retry.retry.attempts = 2;
          # Both slots are listed. The health check takes a stopped slot out
          # within one interval, and the retry above covers the gap, so only
          # the running slot gets traffic. Traefik logs a warning for the idle
          # slot on every check, so the interval is not shorter than this.
          services.wit-calendar.loadBalancer = {
            servers = [
              { url = "http://127.0.0.1:${toString cfg.port}"; }
              { url = "http://127.0.0.1:${toString cfg.altPort}"; }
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
  };
}
