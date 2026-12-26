# An x86_64-linux Nix build machine, running as a Docker container on a Mac.
#
# nix-darwin's own `nix.linux-builder` covers aarch64-linux only: it is a VM
# that runs the Mac's own architecture natively. Half the fleet is x86_64-linux
# (nymphadora, mrm-prod, mrm-staging), so `nix flake check` and any
# `deploy-rs` run that builds locally stop with:
#
#   Failed to find a machine for remote build!
#   required (system, features): (x86_64-linux, [])
#
# This fills that gap. Docker Desktop runs the container under Rosetta, so the
# builds are translated, not interpreted: slower than native, far faster than
# qemu. The container's /nix is a named Docker volume, so its store persists
# across restarts and later builds are incremental.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.castle.nixDockerBuilder;

  # Key material, kept out of the nix store: it is generated on this machine and
  # must not be world readable.
  #
  # Nothing here is bind mounted into the container. Docker Desktop's file
  # sharing runs as the logged-in user, so it cannot read a root-only directory
  # and refuses the mount with "error while creating mount source path ...
  # permission denied". The container is fed through its environment instead.
  stateDir = "/private/var/lib/nix-docker-builder";

  hostKey = "${stateDir}/ssh_host_ed25519_key";
  clientKey = "${stateDir}/id_ed25519";
  knownHosts = "${stateDir}/known_hosts";

  # Runs as PID 1 inside the container. Written as plain text, not
  # writeShellScript, because it is interpreted by the container's Linux shell
  # and must not carry a macOS shebang.
  setupScript = pkgs.writeText "nix-docker-builder-setup.sh" ''
    set -eu

    export NIX_CONFIG="experimental-features = nix-command flakes"

    nixdir=$(dirname "$(command -v nix)")

    # Only runs on the first boot of a fresh volume: the /nix volume persists,
    # and openssh is installed into the root profile, which lives inside it.
    if [ ! -x /root/.nix-profile/bin/sshd ]; then
      echo "installing openssh"
      nix profile install nixpkgs#openssh
    fi

    # ssh-ng runs `nix daemon --stdio` on the far side, in a non-interactive
    # session that gets the default PATH. nix has to be findable there.
    mkdir -p /usr/bin
    for b in nix nix-store nix-daemon nix-build; do
      [ -e "$nixdir/$b" ] && ln -sf "$nixdir/$b" "/usr/bin/$b"
    done

    # /etc/passwd, /etc/group and /etc/shadow ship as symlinks into the nix
    # store. Appending to one writes through to a store path, which corrupts it
    # and leaves the container runtime unable to resolve users at all. Replace
    # them with real files first.
    for f in passwd group shadow; do
      if [ -L "/etc/$f" ]; then
        cp -L "/etc/$f" "/etc/$f.real"
        mv "/etc/$f.real" "/etc/$f"
      fi
    done

    # The image ships root as `root:!:`, and OpenSSH refuses a locked account
    # even for a key-only login. `*` means no password can ever match, which is
    # what we want: keys work, passwords never do. Done with shell built-ins
    # because the image has no sed.
    while IFS= read -r line; do
      case "$line" in
      root:*) printf 'root:*:%s\n' "''${line#root:*:}" ;;
      *) printf '%s\n' "$line" ;;
      esac
    done </etc/shadow >/etc/shadow.new
    mv /etc/shadow.new /etc/shadow
    chmod 600 /etc/shadow

    # OpenSSH drops privileges to a dedicated user and chroots to an empty
    # directory. Neither exists in this image.
    grep -q '^sshd:' /etc/passwd || echo 'sshd:x:498:498:sshd:/var/empty:/bin/false' >>/etc/passwd
    grep -q '^sshd:' /etc/group || echo 'sshd:x:498:' >>/etc/group
    mkdir -p /var/empty /run/sshd
    chmod 755 /var/empty

    # Handed in through the environment, because Docker Desktop cannot bind
    # mount the root-only directory these live in on the Mac. sshd wants both
    # files owned by root and unreadable by anyone else, which is what they get
    # here.
    mkdir -p /etc/ssh /root/.ssh
    chmod 700 /root/.ssh
    ( umask 077
      printf '%s\n' "$BUILDER_HOST_KEY" >/etc/ssh/ssh_host_ed25519_key
      printf '%s\n' "$BUILDER_AUTHORIZED_KEY" >/root/.ssh/authorized_keys
    )

    # filter-syscalls, not sandbox: Rosetta cannot load an x86 seccomp BPF
    # program, so nix fails every build with "unable to load seccomp BPF
    # program: Invalid argument" while it sets the build environment up. Only
    # the syscall filter is dropped. The mount, network and user namespaces
    # that make a build pure are still in force.
    mkdir -p /etc/nix
    cat >/etc/nix/nix.conf <<EOF
    experimental-features = nix-command flakes
    max-jobs = auto
    cores = 0
    trusted-users = root
    sandbox = true
    filter-syscalls = false
    EOF

    cat >/etc/ssh/sshd_config <<'EOF'
    Port 22
    HostKey /etc/ssh/ssh_host_ed25519_key
    PermitRootLogin prohibit-password
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    AuthorizedKeysFile /root/.ssh/authorized_keys
    UsePAM no
    PrintMotd no
    EOF

    # sshd builds a fresh environment for each session, so this is belt and
    # braces. It still keeps the key out of `docker exec ... env`.
    unset BUILDER_SETUP BUILDER_HOST_KEY BUILDER_AUTHORIZED_KEY

    echo "sshd starting"
    exec /root/.nix-profile/bin/sshd -D -e -f /etc/ssh/sshd_config
  '';

  # Supervises the container. launchd keeps this in the foreground, so
  # `docker run` runs attached and launchd restarts it if it stops.
  supervisor = pkgs.writeShellScript "nix-docker-builder" ''
    set -euo pipefail
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin

    log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }

    docker=${lib.escapeShellArg cfg.dockerPath}

    # Docker Desktop is a user application, so at boot this daemon starts long
    # before there is a daemon to talk to. Wait a while, then give up and let
    # launchd retry after ThrottleInterval rather than spin.
    for _ in $(seq 1 60); do
      "$docker" info >/dev/null 2>&1 && break
      sleep 5
    done
    if ! "$docker" info >/dev/null 2>&1; then
      log "docker is not running; giving up for now"
      exit 1
    fi

    mkdir -p ${stateDir}
    chmod 700 ${stateDir}

    # Generated here, once, and never leaves this machine. There is nothing to
    # put in agenix: the pair is meaningless anywhere else, and a container on
    # loopback is the only thing that ever sees it.
    if [ ! -f ${clientKey} ]; then
      log "generating builder keys"
      ssh-keygen -q -t ed25519 -N "" -C "nix-docker-builder client" -f ${clientKey}
    fi
    if [ ! -f ${hostKey} ]; then
      ssh-keygen -q -t ed25519 -N "" -C "nix-docker-builder host" -f ${hostKey}
    fi

    # Keyed by the HostKeyAlias from ssh_config, not by host and port, so the
    # entry stays valid if the port ever moves.
    printf '%s %s\n' ${lib.escapeShellArg cfg.hostAlias} "$(cut -d' ' -f1,2 ${hostKey}.pub)" \
      >${knownHosts}
    chmod 644 ${knownHosts}

    # A container left over from a crash still holds the port.
    "$docker" rm -f ${cfg.containerName} >/dev/null 2>&1 || true

    # Passed by name, so the values never appear in the process table. They do
    # appear in `docker inspect`, which only this Mac's own admin user can run,
    # and the host key only ever authenticates a container on loopback.
    BUILDER_SETUP=$(cat ${setupScript})
    BUILDER_HOST_KEY=$(cat ${hostKey})
    BUILDER_AUTHORIZED_KEY=$(cat ${clientKey}.pub)
    export BUILDER_SETUP BUILDER_HOST_KEY BUILDER_AUTHORIZED_KEY

    log "starting ${cfg.containerName} (${cfg.system})"
    exec "$docker" run --rm \
      --name ${cfg.containerName} \
      --platform ${cfg.platform} \
      --publish 127.0.0.1:${toString cfg.port}:22 \
      --volume ${cfg.volumeName}:/nix \
      --env BUILDER_SETUP \
      --env BUILDER_HOST_KEY \
      --env BUILDER_AUTHORIZED_KEY \
      ${cfg.image} sh -c 'printf "%s\n" "$BUILDER_SETUP" >/setup.sh && exec sh /setup.sh'
  '';
in
{
  options.castle.nixDockerBuilder = {
    enable = lib.mkEnableOption "an x86_64-linux Nix build machine in Docker";

    system = lib.mkOption {
      type = lib.types.str;
      default = "x86_64-linux";
      description = "Nix system this builder claims to build for.";
    };

    platform = lib.mkOption {
      type = lib.types.str;
      default = "linux/amd64";
      description = "Value for `docker run --platform`. Must match `system`.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 31023;
      description = ''
        Loopback port the container's sshd is published on. One above
        nix-darwin's linux-builder, which uses 31022.
      '';
    };

    maxJobs = lib.mkOption {
      type = lib.types.int;
      default = 4;
      description = "Derivations nix may build here at once.";
    };

    image = lib.mkOption {
      type = lib.types.str;
      default = "nixos/nix:latest";
      description = ''
        Container image. It only has to provide nix; openssh is installed into
        the persistent /nix volume on first start.
      '';
    };

    containerName = lib.mkOption {
      type = lib.types.str;
      default = "nix-docker-builder";
      description = "Name of the container.";
    };

    volumeName = lib.mkOption {
      type = lib.types.str;
      default = "nix-docker-builder-store";
      description = ''
        Docker volume holding the builder's /nix. Delete it with
        `docker volume rm` to reclaim the disk it grows into; the next start
        rebuilds it from the image.
      '';
    };

    hostAlias = lib.mkOption {
      type = lib.types.str;
      default = "nix-docker-builder";
      description = ''
        ssh alias for the builder. nix's build machine list has no field for a
        port, so the port lives in an ssh_config block under this name, exactly
        as nix-darwin does for its own linux-builder.
      '';
    };

    dockerPath = lib.mkOption {
      type = lib.types.str;
      default = "/usr/local/bin/docker";
      description = ''
        The docker CLI. Docker Desktop installs this symlink; the module does
        not manage Docker itself.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.etc."ssh/ssh_config.d/101-nix-docker-builder.conf".text = ''
      Host ${cfg.hostAlias}
        User root
        Hostname 127.0.0.1
        Port ${toString cfg.port}
        HostKeyAlias ${cfg.hostAlias}
        IdentityFile ${clientKey}
        IdentitiesOnly yes
        UserKnownHostsFile ${knownHosts}
        StrictHostKeyChecking yes
    '';

    nix.distributedBuilds = true;

    nix.buildMachines = [
      {
        hostName = cfg.hostAlias;
        systems = [ cfg.system ];
        protocol = "ssh-ng";
        sshUser = "root";
        sshKey = clientKey;
        maxJobs = cfg.maxJobs;
        # Emulated, so it is slower than anything native. Leave it at the
        # floor: nix prefers a higher speed factor when several machines can
        # take the same job.
        speedFactor = 1;
        # No /dev/kvm in a container, so no "kvm" and no NixOS VM tests.
        supportedFeatures = [ "big-parallel" ];
      }
    ];

    # Start the supervisor with `command`, not serviceConfig.ProgramArguments:
    # nix-darwin puts `/bin/wait4path /nix/store` in front of a `command`. The
    # Nix store is a separate volume that is mounted after launchd starts its
    # daemons. With a bare store path, launchd could not find the program at
    # boot, recorded "last exit code = 78: EX_CONFIG" and did not start it
    # again, so the builder was dead after a reboot (last seen 2026-12-22) until
    # someone ran `launchctl kickstart`.
    #
    # Exit 78 is a spawn failure, not a script exit, so it writes nothing to
    # /var/log/nix-docker-builder.log. To see the state:
    #
    #   launchctl print system/org.nixos.nix-docker-builder
    launchd.daemons.nix-docker-builder = {
      command = "${supervisor}";
      serviceConfig = {
        RunAtLoad = true;
        KeepAlive = true;
        # Docker Desktop can take a minute to come up after login, and the
        # supervisor exits non-zero when it is absent. Without this, launchd
        # would retry in a tight loop until it did.
        ThrottleInterval = 60;
        StandardOutPath = "/var/log/nix-docker-builder.log";
        StandardErrorPath = "/var/log/nix-docker-builder.log";
      };
    };

    environment.etc."newsyslog.d/nix-docker-builder.conf".text = ''
      # logfilename                     mode count size  when  flags
      /var/log/nix-docker-builder.log   644  4     2048  *     J
    '';
  };
}
