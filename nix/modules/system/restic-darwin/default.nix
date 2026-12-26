# Restic backups for macOS (nix-darwin).
#
# The NixOS module in ../../services/restic cannot be shared: it is built on
# services.restic.backups, which is systemd-only. This is the launchd
# equivalent. It keeps the same option namespace (castle.backup) and the same
# retention policy, so the two read alike, but it is a laptop-shaped design:
# one job for the home directory, not a job per service.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.castle.backup;

  # A laptop is asleep, offline, or on battery most of the time. Every job here
  # therefore starts by deciding whether it is worth running at all, and exits 0
  # when it is not, so launchd does not record a closed lid as a failure.
  preamble = ''
    log() { printf '%s %s\n' "$(${pkgs.coreutils}/bin/date '+%Y-%m-%d %H:%M:%S')" "$*"; }

    if ! /sbin/route -n get default >/dev/null 2>&1; then
      log "no default route; skipping"
      exit 0
    fi

    # The B2 application key. set -a exports every assignment in the file.
    #
    # launchd has no EnvironmentFile, so the file is sourced by the shell. That
    # is stricter than systemd: systemd accepts FOO=two words unquoted, whereas
    # the shell reads it as a one-off assignment to the command `words` and
    # leaves FOO unset in the script. Values with spaces must therefore be
    # quoted in the file. The check below turns that mistake into a clear
    # failure instead of an authentication error twenty minutes later.
    set -a
    . ${config.age.secrets.restic-env.path} || {
      log "could not read ${config.age.secrets.restic-env.path}"
      exit 1
    }
    set +a

    for v in ${lib.concatStringsSep " " cfg.requiredEnv}; do
      if [ -z "''${!v:-}" ]; then
        log "$v is not set: check quoting in ${config.age.secrets.restic-env.path}"
        exit 1
      fi
    done

    # caffeinate: a machine that idles to sleep mid-run leaves a stale lock on
    # the repository, which then blocks the next run. -i holds off idle sleep,
    # -m holds off disk sleep. Neither stops a lid close.
    restic() {
      /usr/bin/caffeinate -i -m ${pkgs.restic}/bin/restic \
        --repository-file ${config.age.secrets.restic-repo.path} \
        --password-file ${config.age.secrets.restic-password.path} \
        "$@"
    }
  '';

  excludeFile = pkgs.writeText "restic-exclude" (lib.concatLines cfg.exclude);

  backupScript = pkgs.writeShellScript "restic-backup" ''
    set -uo pipefail
    ${preamble}

    restic cat config >/dev/null 2>&1 || restic init || {
      log "repository init failed"
      exit 1
    }

    log "backup starting"
    restic backup \
      --verbose \
      --exclude-file ${excludeFile} \
      --exclude-caches \
      --exclude-if-present .nobackup \
      ${lib.concatMapStringsSep " " (t: "--tag ${lib.escapeShellArg t}") cfg.tags} \
      ${lib.concatMapStringsSep " " lib.escapeShellArg cfg.paths}
    status=$?

    # restic exit 3 means "the snapshot was written, but some files could not
    # be read". On macOS that is almost always TCC: without Full Disk Access,
    # ~/Desktop, ~/Documents and ~/Downloads are unreadable even as root. That
    # is worth a loud log line, but it is not a reason to fail the job and
    # discard an otherwise good snapshot.
    case $status in
      0) log "backup ok" ;;
      3) log "backup ok, but some files were unreadable (exit 3) -- check Full Disk Access for /bin/sh" ;;
      *)
        log "backup FAILED (exit $status)"
        exit $status
        ;;
    esac
  '';

  # Same reasoning as the NixOS module: one prune for the whole repository,
  # separate from the backup run. A tagged `forget --prune` still repacks the
  # entire repository, so doing it per job multiplies the cost for nothing.
  pruneScript = pkgs.writeShellScript "restic-prune" ''
    set -uo pipefail
    ${preamble}

    # Clears locks whose owning process is gone, never a live one. A laptop
    # that sleeps mid-prune is the usual way to strand one.
    restic unlock || true

    restic forget --prune --verbose \
      --group-by host,tags \
      --keep-last 3 --keep-daily 7 --keep-weekly 5 --keep-monthly 12
  '';

  # launchd runs the daemon, but Full Disk Access is granted per executable in
  # System Settings, and every nix store path changes when its input changes.
  # A grant on /nix/store/...-restic-backup would therefore last exactly until
  # the next restic bump.
  #
  # /bin/sh is Apple-signed and never moves. TCC attributes a child process to
  # the responsible parent that spawned it -- the same rule that makes a Full
  # Disk Access grant on Terminal.app cover everything run inside it -- so the
  # grant belongs on /bin/sh and the script must stay a child of it. Do not add
  # `exec` here: that would replace /bin/sh with the script's own interpreter.
  runUnder = script: [
    "/bin/sh"
    "-c"
    "${script}"
  ];
in
{
  options.castle.backup = {
    enable = lib.mkEnableOption "restic backups to Backblaze B2 (launchd)";

    paths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "/Users/jsp" ];
      description = "Paths to back up.";
    };

    tags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "service:home"
        "host:${config.networking.hostName}"
      ];
      defaultText = lib.literalExpression ''[ "service:home" "host:\''${config.networking.hostName}" ]'';
      description = "Tags applied to each snapshot.";
    };

    exclude = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "Exclude patterns, one per line, in restic --exclude-file syntax.";
      default = [
        # The post-quantum agenix key (castle.ageIdentity). The B2 key and
        # restic password are shared with the servers, so a server could read
        # it from this backup and decrypt every PQ secret. If remus is lost,
        # the admin key in 1Password re-keys the secrets to a new one.
        ".config/age"

        # The classic agenix identity: an unencrypted file copy of the
        # 1Password "Main Key", which also signs in to every host. Same risk
        # as above. remus-classic in secrets/secrets.nix replaced the file, and
        # the older snapshots were rewritten to drop it on 2026-12-09. Keep
        # this line: a recovery export of that key may land here again.
        ".ssh/id_ed25519"

        # The post-quantum SSH key. Its passphrase is the only thing between a
        # server that reads this backup and an offline guess at it. If remus is
        # lost, sign in with the 1Password key and make a new one.
        ".ssh/id_mldsa44"

        # The Crane deploy keys (nix/hosts/remus/crane-push.nix). They have no
        # passphrase, and a server that reads this backup could push with them.
        # If remus is lost, make new ones.
        ".config/crane-push"

        # Rebuilt on demand.
        "**/.Trash"
        "**/node_modules"
        "**/.cache"
        "**/.direnv"
        "**/target/debug"
        "Library/Caches"
        "Library/Logs"
        "Library/Application Support/Caches"

        # Xcode and the simulators: tens of gigabytes, all regenerable.
        "Library/Developer/Xcode/DerivedData"
        "Library/Developer/Xcode/Archives"
        "Library/Developer/Xcode/iOS DeviceSupport"
        "Library/Developer/CoreSimulator"

        # Already stored elsewhere. Worse, these are placeholder stubs when the
        # file is evicted, so backing them up captures nothing useful.
        "Library/Mobile Documents"
        "Library/CloudStorage"

        # Container and VM disk images: large, opaque, and rewritten whole on
        # every boot, so each snapshot would store a fresh copy.
        "Library/Containers/com.docker.docker"
        "Library/Group Containers/group.com.docker"
        "**/*.qcow2"
        "**/*.vmdk"

        # Spotlight and friends rebuild these from the files themselves.
        "Library/Metadata/CoreSpotlight"
        "Library/Suggestions"
        "Library/Assistant"
      ];
    };

    requiredEnv = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "B2_ACCOUNT_ID"
        "B2_ACCOUNT_KEY"
      ];
      description = ''
        Variables that must be set after the env secret is sourced. Change this
        if the repository moves off Backblaze B2 to a backend with different
        credential variables.
      '';
    };

    startAt = lib.mkOption {
      type = lib.types.attrsOf lib.types.int;
      default = {
        Hour = 2;
        Minute = 0;
      };
      description = "launchd StartCalendarInterval for the nightly backup.";
    };

    pruneAt = lib.mkOption {
      type = lib.types.attrsOf lib.types.int;
      default = {
        Weekday = 0; # Sunday
        Hour = 5;
        Minute = 0;
      };
      description = "launchd StartCalendarInterval for the weekly prune.";
    };
  };

  config = lib.mkIf cfg.enable {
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

    # Daemons, not agents: these must read every user's files and must run when
    # nobody is logged in.
    launchd.daemons.restic-backup = {
      serviceConfig = {
        ProgramArguments = runUnder backupScript;
        # launchd runs a calendar job as soon as it can once the time has
        # passed, so a laptop that was asleep at 02:00 backs up on wake.
        StartCalendarInterval = [ cfg.startAt ];
        RunAtLoad = false;
        StandardOutPath = "/var/log/restic-backup.log";
        StandardErrorPath = "/var/log/restic-backup.log";
        # Stops a job that fails instantly from looping.
        ThrottleInterval = 300;
        LowPriorityIO = true;
        Nice = 5;
      };
    };

    launchd.daemons.restic-prune = {
      serviceConfig = {
        ProgramArguments = runUnder pruneScript;
        StartCalendarInterval = [ cfg.pruneAt ];
        RunAtLoad = false;
        StandardOutPath = "/var/log/restic-prune.log";
        StandardErrorPath = "/var/log/restic-prune.log";
        ThrottleInterval = 300;
        LowPriorityIO = true;
        Nice = 5;
      };
    };

    # Nothing rotates these otherwise, and a --verbose backup log grows fast.
    # Fields: file, mode, count, size(KB), when, flags. J is bzip2.
    environment.etc."newsyslog.d/restic.conf".text = ''
      # logfilename                mode count size  when  flags
      /var/log/restic-backup.log   644  7     10240 *     J
      /var/log/restic-prune.log    644  4     2048  *     J
    '';

    environment.systemPackages = [ pkgs.restic ];
  };
}
