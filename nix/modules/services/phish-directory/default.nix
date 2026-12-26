# nix/modules/services/phish-directory/default.nix
# phish.directory core (phishdirectory/core): a Rails 8.1 app and its
# PostgreSQL 17 as Docker containers on one host. Runbook: docs/arthur.md.
#
# The shape is the one of nix/modules/services/wit-calendar, with less:
#   - No Redis. Cache, queue and cable are Solid Cache, Solid Queue and Solid
#     Cable, so the app has four PostgreSQL databases (primary, cache, queue,
#     cable) in one container and nothing else.
#   - Traefik is not on this host. alastor's Traefik reaches the two web slots
#     over the tailnet (nix/hosts/alastor/configuration.nix, phish-directory.toml).
#
# JOBS. Solid Queue runs in a container of its own per slot,
# phish-directory-jobs@<slot>, with the slot's image. It is not a Puma plugin:
# on 2 vCPUs a backlog of checks took the CPU from Puma, /up took longer than
# Traefik's 2 second timeout, and the site answered 503 (2026-12-19). The jobs
# container has a low CPU weight and a CPU cap, so Puma wins when both are
# busy. The SQL that jobs send runs in PostgreSQL at full weight, so a backlog
# can still slow pages that query the database. A web slot wants its jobs
# unit, and the jobs unit is bound to the web slot, so a deploy starts and
# stops both together. A deploy also waits for the new slot's jobs to
# heartbeat before it stops the old slot.
#
# DEPLOYS. CI builds ghcr.io/phishdirectory/core:<sha>, joins the tailnet and
# connects as phish-directory-deploy. That key has a forced command
# (phish-directory-deploy-ssh), which runs only:
#   sudo phish-directory-deploy ghcr.io/phishdirectory/core:<tag>
#
# Two web slots, a and b. A deploy:
#   1. writes the new image to slot-<idle>.image only, and starts the idle slot.
#      The slot runs `rails db:prepare` first, while the old slot still serves,
#      so a migration must be safe next to the old code (strong_migrations).
#   2. waits until the new slot answers /up. On any failure it stops the new
#      slot and removes its image file. The serving slot is not touched.
#   3. on success, writes image-ref and active-slot, and stops the old slot.
# Each slot reads its own slot-<slot>.image, so a restart of the serving slot
# never picks up an image that did not pass /up.
#
# The deploy runs in a transient systemd unit, so a dropped SSH session does
# not stop it halfway, and under a lock, so two deploys cannot race.
#
# nixos-rebuild and deploy-rs never restart a web slot (restartIfChanged is
# off): that would take the site down for the length of a cold start. After a
# change to this module or to the env file, run `sudo phish-directory-deploy
# --swap`, which moves the current image to the other slot with no downtime.
#
# A RESTART OF THE DATABASE OR OF DOCKER IS A SHORT OUTAGE. The web slots need
# both, so a stop of either stops the serving slot. When the database starts
# again, it starts phish-directory-start, which starts the slot in
# active-slot. Docker starts the database the same way. The slot then has a
# cold start (db:prepare, then boot). A switch that changes the database unit
# or the Docker package does this, so plan such a switch like a deploy.
#
# PORTS. Each slot's container publishes Thruster (container port 80) on
# loopback only. A socket proxy carries each loopback port to a tailnet port:
# slot a to 3000, slot b to 3002. The firewall opens those on tailscale0 only,
# and the tailnet policy (jaspermayone/infra) already lets tag:ingress (alastor) reach tag:app
# on tcp:3000 and tcp:3002. Never publish a container port on a non-loopback
# address: Docker's port rules skip the NixOS firewall, and the VM sits on the
# server VLAN.
#
# CLIENT ADDRESSES. Cloudflare -> alastor Traefik (trusts Cloudflare's ranges,
# appends the edge it saw, and removes the Forwarded header) -> tailnet ->
# socket proxy -> docker-proxy -> Thruster -> Puma. Thruster passes
# X-Forwarded-For on and appends the Docker gateway (FORWARD_HEADERS, set
# below). The app skips its own hops (loopback, private ranges, tailnet) from
# the right to find the edge. If the edge is Cloudflare, the client is
# CF-Connecting-IP (config/client_ip.rb in the app).
#
# Env file (phish-directory-env.age) must contain:
#   RAILS_MASTER_KEY=...                    contents of config/credentials/production.key
#   PHISH_DIRECTORY_DATABASE_PASSWORD=...   used by Rails (config/database.yml)
#   POSTGRES_PASSWORD=...                   the same value, for the postgres image's first init
#
# Everything else (Postmark, Lockbox, Blind Index, the vendor API keys) is in
# config/credentials/production.yml.enc in the app repo, which the master key
# opens.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.atelier.services.phish-directory;
  network = "phish-directory";
  stateDir = "/var/lib/phish-directory";
  imageRepo = "ghcr.io/phishdirectory/core";
  imagePattern = "^ghcr\\.io/phishdirectory/core:[A-Za-z0-9._-]+$";
  docker = "${pkgs.docker}/bin/docker";

  # Upstream DNS of the app containers. Docker's embedded resolver on the
  # user network still answers the container names (phish-directory-db) and
  # sends every other name here. Without it the containers used the host's
  # resolvers, the hogwarts DCs, whose queries the Technitium pair filters
  # as `servers` (StevenBlack): known scam domains got NXDOMAIN, so
  # dns_resolvable and http_reachable were wrong, and the intake put 245,000
  # queries in the 2026-12-20 DNS digest. Checking scam sites is the app's
  # job, so it must see the real answers.
  dnsArgs = lib.concatMapStringsSep " " (s: "--dns ${s}") cfg.dnsServers;

  # Loopback port of each slot's container. The socket proxies below carry
  # them to cfg.ports.<slot> on the tailnet.
  loopbackPorts = {
    a = 13000;
    b = 13002;
  };

  # Shell lines that check the slot name in $SLOT and set its loopback $PORT.
  # Every script gets the slot as its first argument: systemd expands %i on a
  # command line, never inside a script's body.
  slotPort = ''
    case "$SLOT" in
      a) PORT=${toString loopbackPorts.a} ;;
      b) PORT=${toString loopbackPorts.b} ;;
      *) echo "unknown slot: $SLOT" >&2; exit 1 ;;
    esac
  '';

  # The same check, for scripts that need no port.
  checkSlot = ''
    case "$SLOT" in
      a | b) ;;
      *) echo "unknown slot: $SLOT" >&2; exit 1 ;;
    esac
  '';

  imageFile = slot: "/run/phish-directory-image-${slot}";

  # The image a slot runs: its own slot file, else the last image that passed
  # /up, else the Nix default.
  resolveImage = pkgs.writeShellScript "phish-directory-resolve-image" ''
    set -eu
    SLOT="$1"
    ${checkSlot}
    if [ -s "${stateDir}/slot-$SLOT.image" ]; then
      IMAGE=$(cat "${stateDir}/slot-$SLOT.image")
    elif [ -s ${stateDir}/image-ref ]; then
      IMAGE=$(cat ${stateDir}/image-ref)
    else
      IMAGE="${cfg.image}"
    fi
    echo "$IMAGE" > "${imageFile "$SLOT"}"
    echo "Slot $SLOT runs $IMAGE"
  '';

  # A failed pull is fatal only when the image is not already on the host, so
  # a registry outage does not stop a restart.
  pullImage = pkgs.writeShellScript "phish-directory-pull" ''
    set -eu
    SLOT="$1"
    ${checkSlot}
    IMAGE=$(cat "${imageFile "$SLOT"}")
    ${lib.optionalString (cfg.registryCredentialsFile != null) ''
      ${docker} login ghcr.io --username phishdirectory \
        --password-stdin < ${cfg.registryCredentialsFile} || true
    ''}
    if ! ${docker} pull "$IMAGE"; then
      ${docker} image inspect "$IMAGE" > /dev/null
      echo "Pull failed. $IMAGE is on the host, so the slot starts with it."
    fi
  '';

  removeContainer = pkgs.writeShellScript "phish-directory-remove-container" ''
    SLOT="$1"
    ${checkSlot}
    ${docker} stop "phish-directory-web-$SLOT" > /dev/null 2>&1 || true
    ${docker} rm "phish-directory-web-$SLOT" > /dev/null 2>&1 || true
  '';

  # Wait for postgres, then create and migrate all four databases (db:prepare
  # is idempotent). The other slot may still serve.
  dbPrepare = pkgs.writeShellScript "phish-directory-db-prepare" ''
    set -eu
    SLOT="$1"
    ${checkSlot}
    IMAGE=$(cat "${imageFile "$SLOT"}")
    until ${docker} exec phish-directory-db \
        pg_isready -U phish_directory -d phish_directory_production -h localhost -q; do
      echo "Waiting for postgres..."
      sleep 2
    done
    exec ${docker} run --rm \
      --name "phish-directory-prepare-$SLOT" \
      --network ${network} \
      --env-file ${cfg.environmentFile} \
      --env RAILS_ENV=production \
      --env PGHOST=phish-directory-db \
      --env PGPORT=5432 \
      "$IMAGE" \
      ./bin/rails db:prepare
  '';

  # Thruster listens on container port 80 and passes requests to Puma on 3000
  # inside the container. FORWARD_HEADERS keeps the X-Forwarded-For that
  # Traefik sent and appends the Docker gateway (Thruster's default without
  # TLS, set here so it does not change under us). The image's entrypoint runs
  # db:prepare once more, which does nothing after the step above.
  startWeb = pkgs.writeShellScript "phish-directory-web-start" ''
    set -eu
    SLOT="$1"
    ${slotPort}
    exec ${docker} run \
      --name "phish-directory-web-$SLOT" \
      --network ${network} \
      ${dnsArgs} \
      --publish "127.0.0.1:$PORT:80" \
      --env-file ${cfg.environmentFile} \
      --env RAILS_ENV=production \
      --env PGHOST=phish-directory-db \
      --env PGPORT=5432 \
      --env FORWARD_HEADERS=true \
      --env CONSOLE_USER=jsp \
      --volume ${stateDir}/storage:/rails/storage \
      --restart no \
      "$(cat "${imageFile "$SLOT"}")"
  '';

  removeJobsContainer = pkgs.writeShellScript "phish-directory-remove-jobs-container" ''
    SLOT="$1"
    ${checkSlot}
    ${docker} stop "phish-directory-jobs-$SLOT" > /dev/null 2>&1 || true
    ${docker} rm "phish-directory-jobs-$SLOT" > /dev/null 2>&1 || true
  '';

  # Solid Queue (bin/jobs: supervisor, dispatcher and the workers of
  # config/queue.yml in the app) with the image of its web slot. The web
  # slot's ExecStartPre wrote that image file and ran db:prepare before this
  # unit starts (it is ordered after the web slot). No port: nothing connects
  # to it. The storage volume is there because report jobs write PDFs to
  # Active Storage. The image's entrypoint runs db:prepare only for
  # `rails server`, so not here.
  #
  # CPU: --cpu-shares 256 is a cgroup weight of 35 against 100 for the web
  # container and the other services (measured on arthur, 2026-12-19: runc
  # maps 1024 shares to 100 on a log scale, not linearly). Puma gets about
  # three quarters of the CPU when both are busy, and jobs still use what is
  # idle. --cpus caps the jobs at 1.5 of the 2
  # vCPUs, so even an idle web slot that wakes up finds CPU at once.
  startJobs = pkgs.writeShellScript "phish-directory-jobs-start" ''
    set -eu
    SLOT="$1"
    ${checkSlot}
    exec ${docker} run \
      --name "phish-directory-jobs-$SLOT" \
      --network ${network} \
      ${dnsArgs} \
      --env-file ${cfg.environmentFile} \
      --env RAILS_ENV=production \
      --env PGHOST=phish-directory-db \
      --env PGPORT=5432 \
      --volume ${stateDir}/storage:/rails/storage \
      --cpu-shares ${toString cfg.jobs.cpuShares} \
      --cpus ${cfg.jobs.cpus} \
      --restart no \
      "$(cat "${imageFile "$SLOT"}")" \
      ./bin/jobs
  '';

  deployScript = pkgs.writeShellApplication {
    name = "phish-directory-deploy";
    runtimeInputs = [
      pkgs.docker
      pkgs.curl
      pkgs.systemd
      pkgs.coreutils
      pkgs.util-linux
    ];
    text = ''
      ARG="''${1:-}"
      if [ "$ARG" != "--swap" ] && ! [[ "$ARG" =~ ${imagePattern} ]]; then
        echo "usage: phish-directory-deploy ${imageRepo}:<tag>" >&2
        echo "       phish-directory-deploy --swap   (the current image, on the other slot)" >&2
        exit 2
      fi

      # Run the deploy in a transient unit, so a dropped SSH session does not
      # stop it halfway. --wait returns the unit's exit status.
      if [ -z "''${PHISH_DIRECTORY_DEPLOY_UNIT:-}" ]; then
        # systemd refuses a second unit of the same name while one runs. A CI
        # job that timed out leaves its deploy running, so wait for it, up to
        # the longest a deploy can take (a 10 minute start, 5 minutes for
        # /up and about 3.5 minutes for the jobs).
        waited=0
        while systemctl is-active --quiet phish-directory-deploy.service; do
          if [ "$waited" -ge 1200 ]; then
            echo "An earlier deploy still runs after 20 minutes." >&2
            exit 1
          fi
          [ "$waited" = 0 ] && echo "An earlier deploy runs. Waiting for it."
          sleep 5
          waited=$((waited + 5))
        done
        start=$(date +%s)
        rc=0
        systemd-run --wait --collect --quiet \
          --unit=phish-directory-deploy \
          --setenv=PHISH_DIRECTORY_DEPLOY_UNIT=1 \
          "$(readlink -f "$0")" "$ARG" || rc=$?
        journalctl --no-pager -o cat -u phish-directory-deploy.service --since "@$start" || true
        exit "$rc"
      fi

      exec 9> /run/phish-directory-deploy.lock
      if ! flock -n 9; then
        echo "Another deploy runs." >&2
        exit 1
      fi

      port_for() {
        local SLOT="$1" PORT
        ${slotPort}
        echo "$PORT"
      }

      # Silent: a refused connection while the slot boots is expected.
      # config.assume_ssl is on, so /up answers 200 over plain HTTP.
      healthy() {
        curl -fs -o /dev/null --max-time 5 "http://127.0.0.1:$1/up"
      }

      # The slot's Solid Queue is up when its supervisor and at least one
      # worker, on the jobs container's hostname, have a heartbeat in the last
      # 150 seconds. Solid Queue beats every 60 seconds and counts a process
      # as dead after 5 minutes; a slow beat must not fail a healthy slot. Its
      # supervisor's kind is "Supervisor(<mode>)", so match the prefix. A web slot that answers /up says nothing about its jobs: the
      # jobs unit is only wanted by it, so a bin/jobs that cannot boot (a bad
      # config/queue.yml or recurring.yml) fails on its own.
      jobs_up() {
        local host
        systemctl is-active --quiet "phish-directory-jobs@$1" || return 1
        host=$(docker inspect -f '{{.Config.Hostname}}' "phish-directory-jobs-$1" 2> /dev/null) || return 1
        [[ "$host" =~ ^[0-9a-f]+$ ]] || return 1
        [ "$(docker exec phish-directory-db psql -U phish_directory \
          -d phish_directory_production_queue -Atc \
          "select bool_or(kind like 'Supervisor%') and bool_or(kind = 'Worker')
             from solid_queue_processes
             where hostname = '$host'
               and last_heartbeat_at > now() - interval '150 seconds'" 2> /dev/null)" = t ]
      }

      stop_other_slots() {
        local slot
        for slot in a b; do
          if [ "$slot" != "$1" ] && systemctl is-active --quiet "phish-directory-web@$slot"; then
            echo "Stopping slot $slot"
            systemctl stop "phish-directory-web@$slot"
          fi
        done
      }

      # The serving slot: the one in active-slot if it runs, else any slot
      # that runs.
      active=""
      recorded=$(cat ${stateDir}/active-slot 2> /dev/null || true)
      if [ -n "$recorded" ] && systemctl is-active --quiet "phish-directory-web@$recorded"; then
        active="$recorded"
      else
        for slot in a b; do
          if systemctl is-active --quiet "phish-directory-web@$slot"; then
            active="$slot"
          fi
        done
      fi

      if [ "$ARG" = "--swap" ]; then
        if [ -z "$active" ]; then
          echo "--swap needs a serving slot, and none runs." >&2
          exit 1
        fi
        IMAGE=$(cat "${imageFile "$active"}")
      else
        IMAGE="$ARG"
        if [ -n "$active" ]; then
          running=$(docker inspect -f '{{.Config.Image}}' "phish-directory-web-$active" 2> /dev/null || true)
          # Only when its jobs run too. Else fall through to a full deploy on
          # the other slot, which starts a fresh jobs unit.
          if [ "$running" = "$IMAGE" ] && healthy "$(port_for "$active")" && jobs_up "$active"; then
            echo "Slot $active already runs $IMAGE, answers /up and runs its jobs."
            echo "$active" > ${stateDir}/active-slot
            stop_other_slots "$active"
            exit 0
          fi
        fi
      fi

      case "$active" in
        a) next=b ;;
        *) next=a ;;
      esac
      next_port=$(port_for "$next")

      # On any failure from here on, stop the new slot and drop its image, so
      # it cannot come up later next to the serving slot.
      ok=0
      cleanup() {
        if [ "$ok" != 1 ]; then
          echo "Deploy failed. Stopping slot $next. Slot ''${active:-none} keeps serving." >&2
          systemctl stop "phish-directory-web@$next" || true
          systemctl reset-failed "phish-directory-web@$next" "phish-directory-jobs@$next" 2> /dev/null || true
          rm -f "${stateDir}/slot-$next.image"
        fi
      }
      trap cleanup EXIT

      echo "Starting slot $next with $IMAGE (serving slot: ''${active:-none})"
      systemctl stop "phish-directory-web@$next" 2> /dev/null || true
      systemctl reset-failed "phish-directory-web@$next" "phish-directory-jobs@$next" 2> /dev/null || true
      echo "$IMAGE" > "${stateDir}/slot-$next.image"
      # Returns once the pull and db:prepare are done and the container starts.
      systemctl start "phish-directory-web@$next"

      deadline=$((SECONDS + 300))
      until healthy "$next_port"; do
        if ! systemctl is-active --quiet "phish-directory-web@$next"; then
          echo "Slot $next stopped before it answered /up." >&2
          exit 1
        fi
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "Slot $next did not answer /up within 5 minutes." >&2
          exit 1
        fi
        sleep 2
      done
      echo "Slot $next answers /up."

      # The new slot's jobs must run before the old slot, and its jobs, stop.
      # Then they must still run 15 seconds later, so a crash loop shows.
      deadline=$((SECONDS + 180))
      until jobs_up "$next"; do
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "The jobs of slot $next did not start within 3 minutes." >&2
          journalctl --no-pager -o cat -n 30 -u "phish-directory-jobs@$next" >&2 || true
          exit 1
        fi
        sleep 3
      done
      host=$(docker inspect -f '{{.Config.Hostname}}' "phish-directory-jobs-$next")
      sleep 15
      if ! jobs_up "$next" \
        || [ "$(docker inspect -f '{{.Config.Hostname}}' "phish-directory-jobs-$next" 2> /dev/null)" != "$host" ]; then
        echo "The jobs of slot $next started, then stopped." >&2
        journalctl --no-pager -o cat -n 30 -u "phish-directory-jobs@$next" >&2 || true
        exit 1
      fi
      echo "Slot $next runs its jobs."

      echo "$IMAGE" > ${stateDir}/image-ref
      echo "$next" > ${stateDir}/active-slot
      ok=1

      # Two Traefik health-check intervals, so Traefik sends traffic to the
      # new slot before the old one goes away.
      sleep 10
      stop_other_slots "$next"
      echo "Deployed $IMAGE to slot $next."
    '';
  };

  # The forced command of the CI deploy key. It accepts `ping` (to check the
  # login while the tailnet settles) or one image ref, and nothing else.
  deploySshScript = pkgs.writeShellScriptBin "phish-directory-deploy-ssh" ''
    cmd="''${SSH_ORIGINAL_COMMAND:-}"
    case "$cmd" in
      ping) echo pong ;;
      ${imageRepo}:*) exec /run/wrappers/bin/sudo -n /run/current-system/sw/bin/phish-directory-deploy "$cmd" ;;
      *)
        echo "usage: ping | ${imageRepo}:<tag>" >&2
        exit 2
        ;;
    esac
  '';

  # A nightly custom-format dump of the primary database, for the restic job
  # of /var/lib (castle.backup.machine). The host excludes the live data
  # directory from that job, so this dump is the backup of the database.
  # Queue, cache and cable are not dumped. After a restore they start empty,
  # so jobs that were waiting in the queue are lost: undelivered report
  # submissions must be sent again by hand (docs/arthur.md, Operations).
  dumpScript = pkgs.writeShellScript "phish-directory-db-dump" ''
    set -euo pipefail
    dir=${stateDir}/dumps
    stamp=$(date -u +%Y-%m-%dT%H%M%SZ)
    tmp="$dir/.phish_directory_production-$stamp.dump.tmp"
    trap 'rm -f "$tmp"' EXIT
    # After a boot both persistent timers fire at once; give postgres 2 minutes.
    for _ in $(seq 60); do
      ${docker} exec phish-directory-db \
        pg_isready -U phish_directory -d phish_directory_production -h localhost -q && break
      sleep 2
    done
    ${docker} exec phish-directory-db \
      pg_dump -U phish_directory -Fc phish_directory_production > "$tmp"
    mv "$tmp" "$dir/phish_directory_production-$stamp.dump"
    rm -f "$dir/LAST_DUMP_FAILED"
    # Keep the newest 7.
    find "$dir" -maxdepth 1 -name 'phish_directory_production-*.dump' -printf '%T@ %p\n' \
      | sort -rn | tail -n +8 | cut -d' ' -f2- | xargs -r rm -f
  '';

  dbServiceDeps = [
    "docker.service"
    "network-online.target"
    "phish-directory-network.service"
  ];
in
{
  options.atelier.services.phish-directory = {
    enable = lib.mkEnableOption "phish.directory core (Rails app and PostgreSQL)";

    image = lib.mkOption {
      type = lib.types.str;
      example = "${imageRepo}:0123456789abcdef0123456789abcdef01234567";
      description = ''
        The image for the first start, pinned to a commit: ${imageRepo}:<40-hex sha>.
        After that, each deploy writes the image that a slot runs to
        ${stateDir}/slot-<slot>.image, which wins over this value.
      '';
    };

    ports = {
      a = lib.mkOption {
        type = lib.types.port;
        default = 3000;
        description = "Tailnet port of web slot a.";
      };
      b = lib.mkOption {
        type = lib.types.port;
        default = 3002;
        description = "Tailnet port of web slot b.";
      };
    };

    dnsServers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "1.1.1.1"
        "8.8.8.8"
      ];
      description = ''
        Resolvers for the web and jobs containers (docker run --dns). Use
        unfiltered public resolvers, not the DCs or the Technitium pair: the
        app must resolve the scam domains it checks. A change takes effect at
        the next deploy or --swap.
      '';
    };

    jobs = {
      cpus = lib.mkOption {
        # Not 0: docker run --cpus 0 means no cap.
        type = lib.types.strMatching "([1-9][0-9]*(\\.[0-9]+)?|0?\\.[0-9]*[1-9][0-9]*)";
        default = "1.5";
        description = ''
          Most CPUs the Solid Queue container of a slot can use (docker run
          --cpus). Keep it below the host's vCPU count, so Puma always has CPU.
          Docker refuses a value above that count, and the jobs never start
          (a deploy then fails). A change takes effect at the next deploy or
          --swap.
        '';
      };
      cpuShares = lib.mkOption {
        type = lib.types.ints.between 2 1024;
        default = 256;
        description = ''
          CPU weight of the Solid Queue container (docker run --cpu-shares).
          On cgroup v2, runc maps 256 to a weight of 35 and 1024 to 100 (on a
          log scale). The web container sets none and keeps the default
          weight of 100, so Puma gets most of the CPU when both are busy.
        '';
      };
    };

    environmentFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        Path to an env file (an agenix secret) with RAILS_MASTER_KEY,
        PHISH_DIRECTORY_DATABASE_PASSWORD and POSTGRES_PASSWORD (the same
        value as the Rails one). See the header of this file. A change takes
        effect at the next deploy or `phish-directory-deploy --swap`.
      '';
    };

    registryCredentialsFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Optional file with a GitHub token that has read:packages, for docker
        pull from ghcr.io. Not needed while the ${imageRepo} package is public.
      '';
    };

    deployAuthorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = ''
        SSH public keys ("ssh-ed25519 AAAA... comment") of the
        phish-directory-deploy CI user. The module adds the options: the key
        works only from the tailnet, with no shell, forwarding or pty, and
        runs only phish-directory-deploy-ssh.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion =
              builtins.match "ghcr\\.io/phishdirectory/core:[0-9a-f]{40}" cfg.image != null
              && cfg.image != "${imageRepo}:${lib.strings.replicate 40 "0"}";
            message = ''
              atelier.services.phish-directory.image must be pinned to a real commit,
              ${imageRepo}:<40-hex sha>, not a moving tag like :main (docs/arthur.md, step 6).
            '';
          }
        ];

        virtualisation.docker = {
          enable = true;
          # Every deploy pulls a new image of about 1 GB. Remove images that no
          # container uses and that are older than a week.
          autoPrune = {
            enable = true;
            dates = "weekly";
            flags = [
              "--all"
              "--filter"
              "until=168h"
            ];
          };
        };

        # ── CI deploy user ──────────────────────────────────────────────────────
        users.users.phish-directory-deploy = lib.mkIf (cfg.deployAuthorizedKeys != [ ]) {
          isNormalUser = true;
          group = "users";
          shell = pkgs.bash;
          # restrict turns off forwarding and the pty. from= accepts the key
          # from the tailnet (Tailscale's CGNAT and ULA ranges) only.
          openssh.authorizedKeys.keys = map (
            key:
            ''restrict,from="100.64.0.0/10,fd7a:115c:a1e0::/48",command="${deploySshScript}/bin/phish-directory-deploy-ssh" ${key}''
          ) cfg.deployAuthorizedKeys;
        };

        environment.systemPackages = [ deployScript ];

        security.sudo.extraRules = lib.mkIf (cfg.deployAuthorizedKeys != [ ]) [
          {
            users = [ "phish-directory-deploy" ];
            commands = [
              {
                # The script checks its one argument against a strict pattern.
                command = "/run/current-system/sw/bin/phish-directory-deploy *";
                options = [ "NOPASSWD" ];
              }
            ];
          }
        ];

        # ── State ───────────────────────────────────────────────────────────────
        # storage/ is Active Storage's Disk service (config/storage.yml, :local).
        # The container runs as uid 1000 (the rails user of the Dockerfile), so
        # that uid owns it. Restore the old files here (docs/arthur.md).
        systemd.tmpfiles.rules = [
          "d ${stateDir} 0755 root root -"
          "d ${stateDir}/db 0700 70 70 -"
          "d ${stateDir}/storage 0750 1000 1000 -"
          "d ${stateDir}/dumps 0700 root root -"
        ];

        # ── Docker network ──────────────────────────────────────────────────────
        systemd.services.phish-directory-network = {
          description = "Create the phish-directory Docker network";
          after = [ "docker.service" ];
          requires = [ "docker.service" ];
          wantedBy = [ "multi-user.target" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = pkgs.writeShellScript "phish-directory-network-create" ''
              ${docker} network inspect ${network} >/dev/null 2>&1 || \
                ${docker} network create ${network}
            '';
          };
        };

        # ── PostgreSQL 17 ───────────────────────────────────────────────────────
        # 17 because the production dump is from PostgreSQL 17 (pg_dump -Fc).
        # The alpine image has the contrib extensions that db/schema.rb enables
        # (fuzzystrmatch, pg_stat_statements, pg_trgm, pgcrypto). PgHero reads
        # pg_stat_statements, which returns no rows unless the library loads at
        # server start. A change to this unit restarts the database. That
        # stops the serving slot, and phish-directory-start starts it again
        # (see the header): a short outage.
        systemd.services.phish-directory-db = {
          description = "phish.directory PostgreSQL";
          after = dbServiceDeps;
          wants = [ "network-online.target" ];
          requires = [
            "docker.service"
            "phish-directory-network.service"
          ];
          # docker.service too: a restart of Docker stops this unit (requires),
          # and Docker's start must start it again.
          wantedBy = [
            "multi-user.target"
            "docker.service"
          ];
          serviceConfig = {
            Type = "simple";
            ExecStartPre = [
              "-${docker} stop phish-directory-db"
              "-${docker} rm phish-directory-db"
              # Not fatal: the image stays on the host between restarts.
              "-${docker} pull postgres:17-alpine"
            ];
            ExecStart = ''
              ${docker} run \
                --name phish-directory-db \
                --network ${network} \
                --env-file ${cfg.environmentFile} \
                --env POSTGRES_USER=phish_directory \
                --env POSTGRES_DB=phish_directory_production \
                --volume ${stateDir}/db:/var/lib/postgresql/data \
                --shm-size 256m \
                --restart no \
                postgres:17-alpine \
                -c shared_preload_libraries=pg_stat_statements \
                -c pg_stat_statements.track=all
            '';
            ExecStop = "${docker} stop --time 60 phish-directory-db";
            TimeoutStopSec = "75s";
            Restart = "on-failure";
            RestartSec = "10s";
            StandardOutput = "journal";
            StandardError = "journal";
            SyslogIdentifier = "phish-directory-db";
          };
        };

        # ── Web (Thruster + Puma), two slots ────────────────────────────────────
        systemd.services."phish-directory-web@" = {
          description = "phish.directory web (slot %i)";
          after = dbServiceDeps ++ [ "phish-directory-db.service" ];
          # The slot's Solid Queue container starts with it (see JOBS above).
          wants = [
            "network-online.target"
            "phish-directory-jobs@%i.service"
          ];
          requires = [
            "docker.service"
            "phish-directory-network.service"
            "phish-directory-db.service"
          ];
          # A restart here is an outage. Deploys and --swap restart slots.
          restartIfChanged = false;
          # A slot that keeps failing (a bad migration, say) stops trying after
          # three starts in ten minutes, and does not loop on db:prepare.
          startLimitIntervalSec = 600;
          startLimitBurst = 3;

          serviceConfig = {
            Type = "simple";
            ExecStartPre = [
              "${resolveImage} %i"
              "${pullImage} %i"
              "${removeContainer} %i"
              "${dbPrepare} %i"
            ];
            ExecStart = "${startWeb} %i";
            # Puma finishes open requests before the container exits. Give it
            # more than Docker's 10 seconds.
            ExecStop = "${docker} stop --time 30 phish-directory-web-%i";
            ExecStopPost = "-${docker} stop --time 5 phish-directory-prepare-%i";
            TimeoutStopSec = "45s";
            # The first start pulls the image and migrates, which can take minutes.
            TimeoutStartSec = "10min";
            # docker run exits with 143 when docker stop sends SIGTERM. Without
            # this, a slot that a deploy stopped shows as failed.
            SuccessExitStatus = "143";
            Restart = "on-failure";
            RestartSec = "10s";
            StandardOutput = "journal";
            StandardError = "journal";
            SyslogIdentifier = "phish-directory-web";
          };
        };

        # ── Jobs (Solid Queue), one per web slot ────────────────────────────────
        # bindsTo: a stop of the web slot (a deploy's stop_other_slots, a
        # database restart) stops its jobs too, and the jobs never run without
        # their slot. after: the web slot's ExecStartPre wrote the image file
        # and ran db:prepare first.
        systemd.services."phish-directory-jobs@" = {
          description = "phish.directory jobs (slot %i)";
          after = [ "phish-directory-web@%i.service" ];
          bindsTo = [ "phish-directory-web@%i.service" ];
          # A restart only pauses jobs, but it would pick up the image file of
          # the slot, so leave restarts to deploys, as for the web slots.
          restartIfChanged = false;
          # No start limit, unlike the web slots: there is no db:prepare to
          # loop on, and a jobs unit parked in start-limit-hit after a short
          # database outage would stop all checks while the site looks fine.
          startLimitIntervalSec = 0;

          serviceConfig = {
            Type = "simple";
            ExecStartPre = "${removeJobsContainer} %i";
            ExecStart = "${startJobs} %i";
            # Solid Queue stops claiming, waits its shutdown_timeout for
            # running jobs, then puts the rest back in the queue.
            ExecStop = "${docker} stop --time 30 phish-directory-jobs-%i";
            ExecStopPost = "-${removeJobsContainer} %i";
            TimeoutStopSec = "45s";
            SuccessExitStatus = "143";
            Restart = "on-failure";
            RestartSec = "30s";
            StandardOutput = "journal";
            StandardError = "journal";
            SyslogIdentifier = "phish-directory-jobs";
          };
        };

        # At boot, and after every start of the database, start the slot that
        # served last. The web slots require the database, so a stop of the
        # database stops them, and nothing else starts them again. partOf
        # stops this unit with the database, so the next database start runs
        # it again. --no-block, so boot and a nixos activation do not wait for
        # a cold start (pull and migrate).
        systemd.services.phish-directory-start = {
          description = "Start the serving phish.directory web slot";
          after = [ "phish-directory-db.service" ];
          partOf = [ "phish-directory-db.service" ];
          wantedBy = [
            "multi-user.target"
            "phish-directory-db.service"
          ];
          restartIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = pkgs.writeShellScript "phish-directory-start" ''
              slot=$(cat ${stateDir}/active-slot 2>/dev/null || echo a)
              case "$slot" in a|b) ;; *) slot=a ;; esac
              exec ${pkgs.systemd}/bin/systemctl start --no-block "phish-directory-web@$slot"
            '';
          };
        };

        networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
          cfg.ports.a
          cfg.ports.b
        ];

        systemd.services.phish-directory-db-dump = {
          description = "Dump the phish.directory primary database";
          after = [ "phish-directory-db.service" ];
          requires = [ "phish-directory-db.service" ];
          onFailure = [ "phish-directory-db-dump-failed.service" ];
          # A dump that fails because the db container restarts gets two more
          # tries before the failure is recorded.
          startLimitIntervalSec = 3600;
          startLimitBurst = 3;
          serviceConfig = {
            Type = "oneshot";
            ExecStart = dumpScript;
            Restart = "on-failure";
            RestartSec = "10min";
          };
        };

        # No alerting exists on this host. A failed dump leaves a marker next
        # to the dumps and an error in the journal; docs/arthur.md says where
        # to look.
        systemd.services.phish-directory-db-dump-failed = {
          description = "Record a failed phish.directory database dump";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = pkgs.writeShellScript "phish-directory-db-dump-failed" ''
              date -u +%Y-%m-%dT%H:%M:%SZ > ${stateDir}/dumps/LAST_DUMP_FAILED
              echo "<3>The nightly phish.directory database dump failed."
            '';
          };
        };

        # 01:30, before the nightly restic run at 02:00 (castle.backup).
        systemd.timers.phish-directory-db-dump = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*-*-* 01:30:00";
            Persistent = true;
          };
        };
      }

      # ── Tailnet ports for alastor's Traefik ─────────────────────────────────
      # One socket proxy per slot, from cfg.ports.<slot> to the slot's loopback
      # port. A connection to a stopped slot fails, so the Traefik health check
      # takes that slot out.
      {
        systemd.sockets = lib.mapAttrs' (
          slot: _:
          lib.nameValuePair "phish-directory-proxy-${slot}" {
            wantedBy = [ "sockets.target" ];
            listenStreams = [ (toString cfg.ports.${slot}) ];
          }
        ) loopbackPorts;

        systemd.services = lib.mapAttrs' (
          slot: port:
          lib.nameValuePair "phish-directory-proxy-${slot}" {
            description = "TCP proxy from the tailnet to phish.directory web slot ${slot}";
            requires = [ "phish-directory-proxy-${slot}.socket" ];
            after = [ "phish-directory-proxy-${slot}.socket" ];
            serviceConfig = {
              ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 127.0.0.1:${toString port}";
              DynamicUser = true;
              PrivateTmp = true;
              ProtectSystem = "strict";
              ProtectHome = true;
              NoNewPrivileges = true;
            };
          }
        ) loopbackPorts;
      }
    ]
  );
}
