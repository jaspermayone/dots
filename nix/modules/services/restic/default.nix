# Restic backup module for NixOS
# Credit: Based on implementation by krn (https://github.com/taciturnaxolotl/dots)
#
# Provides automated backups to Backblaze B2 (or any restic-compatible backend)
# with per-service configuration, database handling, and an interactive CLI.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.castle.backup;

  # Paths that the whole-machine preset always skips.
  #
  # Everything here is either regenerable from a registry, rebuilt on boot, or
  # captured better by another job. Note what is NOT here:
  # /var/lib/docker/volumes — named volumes hold real application state (Rails
  # /rails/storage uploads, for example) and must be in the snapshot.
  machineExclude = [
    # Docker's image and layer store; `docker pull` rebuilds all of it.
    "/var/lib/docker/overlay2"
    "/var/lib/docker/image"
    "/var/lib/docker/containers"
    "/var/lib/docker/buildkit"
    "/var/lib/docker/tmp"
    "/var/lib/docker/network"
    "/var/lib/docker/plugins"
    # The same store on a host where Docker uses the containerd image store,
    # the default for new installs since Docker 29.
    "/var/lib/docker/containerd"
    "/var/lib/docker/rootfs"
    "/var/lib/containerd"

    # A live cluster directory is not a consistent backup. The postgres job
    # below takes a pg_dumpall instead.
    "/var/lib/postgresql"

    # agenix identities (castle.ageIdentity: /var/lib/agenix/identity.pq).
    # Every host shares one B2 key and one restic password, so a host that can
    # read its own backups can read another host's. A snapshot of a host's age
    # key would let any other host decrypt that host's secrets from git. A lost
    # key is replaced, not restored: the module makes a new one on activation,
    # and the admin key in 1Password re-keys the secrets to it.
    "/var/lib/agenix"

    # Rebuilt by systemd/NixOS on activation.
    "/var/lib/systemd"
    "/var/lib/nixos"

    "*.log"
    "node_modules"
  ];

  # Create a restic backup job for a service
  mkBackupJob = name: serviceCfg: {
    inherit (serviceCfg) paths;
    exclude = serviceCfg.exclude;

    initialize = true;

    # Use secrets from agenix
    environmentFile = config.age.secrets.restic-env.path;
    repositoryFile = config.age.secrets.restic-repo.path;
    passwordFile = config.age.secrets.restic-password.path;

    # Tags for easier filtering during restore
    extraBackupArgs = (map (t: "--tag ${t}") (serviceCfg.tags or [ "service:${name}" ])) ++ [
      "--verbose"
    ];

    # Prune is handled by the separate weekly restic-prune unit below, so
    # nightly backups don't also fire a prune storm. Empty pruneOpts tells the
    # upstream module to skip the inline `forget --prune` step entirely.
    pruneOpts = [ ];

    # Backup schedule (nightly at 2 AM + random delay)
    timerConfig = {
      OnCalendar = "02:00";
      RandomizedDelaySec = "2h";
      Persistent = true;
    };

    # Pre/post backup hooks for database consistency
    backupPrepareCommand = lib.optionalString (
      serviceCfg.preBackup or null != null
    ) serviceCfg.preBackup;
    backupCleanupCommand = lib.optionalString (
      serviceCfg.postBackup or null != null
    ) serviceCfg.postBackup;
  };

in
{
  imports = [ ./cli.nix ];

  options.castle.backup = {
    enable = lib.mkEnableOption "Restic backup system";

    services = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            enable = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Enable backups for this service";
            };

            paths = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              description = "Paths to back up";
            };

            exclude = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [
                "*.log"
                "node_modules"
                ".git"
              ];
              description = "Glob patterns to exclude from backup";
            };

            tags = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Tags to apply to snapshots";
            };

            preBackup = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Command to run before backup (e.g., stop service, checkpoint DB)";
            };

            postBackup = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Command to run after backup (e.g., restart service)";
            };
          };
        }
      );
      default = { };
      description = "Per-service backup configurations";
    };

    machine = {
      enable = lib.mkEnableOption ''
        the whole-machine preset: one job for /var/lib and, where PostgreSQL
        runs, one job for a pg_dumpall.

        Back up /var/lib as a unit rather than listing each service's dataDir.
        A hand-written list goes stale silently — a new service is simply
        missing from the next snapshot, and nobody finds out until a restore.
      '';

      extraExclude = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "/var/lib/some-cache" ];
        description = "Host-specific paths to add to the /var/lib exclude list.";
      };

      postgres = lib.mkOption {
        type = lib.types.bool;
        default = config.services.postgresql.enable;
        defaultText = lib.literalExpression "config.services.postgresql.enable";
        description = "Dump all PostgreSQL databases before each backup run.";
      };

      dumpDir = lib.mkOption {
        type = lib.types.str;
        default = "/var/backup/postgres";
        description = "Directory the PostgreSQL dump is written to.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Ensure secrets are defined
    assertions = [
      {
        assertion = config.age.secrets ? restic-env;
        message = "castle.backup requires age.secrets.restic-env to be defined";
      }
      {
        assertion = config.age.secrets ? restic-repo;
        message = "castle.backup requires age.secrets.restic-repo to be defined";
      }
      {
        assertion = config.age.secrets ? restic-password;
        message = "castle.backup requires age.secrets.restic-password to be defined";
      }
    ];

    # The whole-machine preset is just more entries in castle.backup.services,
    # so a host can still declare extra jobs of its own next to them.
    castle.backup.services = lib.mkIf cfg.machine.enable (
      {
        varlib = {
          paths = [ "/var/lib" ];
          tags = [
            "service:varlib"
            "host:${config.networking.hostName}"
          ];
          exclude = machineExclude ++ cfg.machine.extraExclude;
        };
      }
      // lib.optionalAttrs cfg.machine.postgres {
        postgres = {
          paths = [ cfg.machine.dumpDir ];
          tags = [
            "service:postgres"
            "host:${config.networking.hostName}"
          ];

          # The upstream module runs these through `pkgs.writeScript`, which
          # adds no shebang, so each one has to carry its own.
          preBackup = ''
            #!${pkgs.runtimeShell}
            set -euo pipefail
            ${pkgs.coreutils}/bin/install -d -m 0700 ${cfg.machine.dumpDir}
            # runuser, not `-U postgres`: the unit is root, and the cluster
            # authenticates local connections by peer, so the OS user has to
            # actually be postgres.
            ${pkgs.util-linux}/bin/runuser -u postgres -- \
              ${config.services.postgresql.package}/bin/pg_dumpall \
              > ${cfg.machine.dumpDir}/all.sql
          '';

          # The dump is a plaintext copy of every database. Keep it only for
          # as long as the snapshot needs it.
          postBackup = ''
            #!${pkgs.runtimeShell}
            ${pkgs.coreutils}/bin/rm -f ${cfg.machine.dumpDir}/all.sql
          '';
        };
      }
    );

    # Create restic backup jobs for each enabled service
    services.restic.backups = lib.mapAttrs mkBackupJob (lib.filterAttrs (n: v: v.enable) cfg.services);

    systemd.services =
      # A restic that hangs keeps its job in "activating" for ever, and the timer
      # then starts no later run: the backups stop and nothing fails. The limit
      # makes the hang a failed unit, and the next night runs again. A normal run
      # takes minutes. A first backup of a large host can need more: restic keeps
      # what it uploaded, so the next run continues, or set the limit higher on
      # that host.
      lib.mapAttrs' (
        name: _:
        lib.nameValuePair "restic-backups-${name}" {
          serviceConfig.TimeoutStartSec = lib.mkDefault "1h";
        }
      ) (lib.filterAttrs (_: v: v.enable) cfg.services)
      // {
        # ONE weekly prune for the whole repository.
        #
        # Per-service `forget --prune --tag service:X` looks cheaper but is not:
        # the tag only picks which *snapshots to forget*; the prune that follows
        # still walks and repacks the entire repository. N services therefore mean
        # N full-repo repacks per week, which is enough to blow a B2 Class B
        # transaction cap, wedge a prune mid-run, and leave an exclusive lock that
        # blocks every backup until someone notices.
        #
        # `--group-by host,tags` applies the retention policy independently to each
        # host/tag group, so per-service retention is preserved exactly, but the
        # repository is only repacked once.
        restic-prune = {
          description = "Weekly restic forget/prune for all services";
          serviceConfig = {
            Type = "oneshot";
            EnvironmentFile = config.age.secrets.restic-env.path;
            # A prune that hangs holds the repo's exclusive lock and blocks every
            # backup until someone notices. Bound it; restic releases its lock on
            # SIGTERM.
            TimeoutStartSec = "6h";
          };
          script = ''
            set -euo pipefail

            restic() {
              ${pkgs.restic}/bin/restic \
                --repository-file ${config.age.secrets.restic-repo.path} \
                --password-file ${config.age.secrets.restic-password.path} \
                "$@"
            }

            # Clear locks whose owning process is gone (e.g. a prune killed
            # mid-run). This only removes *stale* locks, never a live one.
            restic unlock || true

            restic forget --prune --verbose \
              --group-by host,tags \
              --keep-last 3 --keep-daily 7 --keep-weekly 5 --keep-monthly 12
          '';
        };
      };

    systemd.timers.restic-prune = {
      description = "Weekly restic prune (Sun)";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "Sun *-*-* 05:00:00";
        RandomizedDelaySec = "1h";
        Persistent = true;
      };
    };

    # Add restic and sqlite to system packages for manual operations
    environment.systemPackages = [
      pkgs.restic
      pkgs.sqlite
    ];
  };
}
