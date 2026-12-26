# Start nix.linux-builder when a build needs it, and stop it when it is idle.
#
# nix-darwin runs the VM all the time. qemu never gives guest memory back to
# macOS, so after one large build an idle VM kept its full 24 GB. On 2026-12-23
# that put remus (64 GB) under memory pressure with 10 GB of swap in use.
#
# Start: nix-daemon reaches the builder over ssh, as root. The ProxyCommand
# below starts the launchd job, waits for the guest's sshd, then connects.
# Stop: a watcher beside qemu shuts the guest down after `idleMinutes` without
# an ssh connection. nix holds its connection open for the whole build, so a
# long build is never idle.
#
# To start it by hand:
#   sudo launchctl kickstart system/org.nixos.linux-builder
#
# Remove this file if nix-darwin gets its own on-demand mode.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  port = "31022"; # fixed in nix-darwin's linux-builder module
  idleMinutes = 15;
  bootTimeout = 180; # seconds; a normal boot takes less than 30
  path = "/usr/bin:/bin:/usr/sbin:/sbin";

  log = "/var/log/linux-builder.log";

  # State of the running VM, both made by root and removed at each start.
  # ready: sshd answered. stopping: the idle watcher is shutting the VM down.
  readyFile = "/var/run/linux-builder.ready";
  stoppingFile = "/var/run/linux-builder.stopping";

  connect = pkgs.writeShellScript "linux-builder-connect" ''
    export PATH=${path}

    # Only root can start the VM or read the builder's key.
    if [ "$(id -u)" -ne 0 ]; then
      echo "linux-builder: connect as root (sudo ssh linux-builder)" >&2
      exit 1
    fi

    ready() {
      local banner=
      [ ! -e ${stoppingFile} ] || return 1
      # The port is free while the VM is off, and the guest's host key is
      # public, so every listener on the port must belong to root. One from
      # another user on 127.0.0.1 would win over qemu's wildcard address.
      [ "$(lsof -nP -Fu -iTCP:${port} -sTCP:LISTEN | grep '^u' | sort -u)" = u0 ] || return 1
      # Read the ssh banner once for each start of the VM. qemu accepts
      # connections before the guest's sshd is up, so a port check is not
      # enough. Not on each connection: sshd penalises an address that often
      # connects without a login, and a build opens many connections.
      [ ! -e ${readyFile} ] || return 0
      { exec 3<>/dev/tcp/127.0.0.1/${port}; } 2>/dev/null || return 1
      read -r -t 2 -n 4 banner <&3 2>/dev/null
      exec 3>&-
      [ "$banner" = "SSH-" ] && touch ${readyFile}
    }

    deadline=$((SECONDS + ${toString bootTimeout}))
    until ready; do
      if [ "$SECONDS" -ge "$deadline" ]; then
        echo "linux-builder did not start in ${toString bootTimeout} seconds, see ${log}" >&2
        exit 1
      fi
      # Does nothing while the job runs. It is in the loop because the first
      # call can land while an idle VM is still on its way down.
      launchctl kickstart system/org.nixos.linux-builder >&2 || true
      sleep 1
    done

    exec nc 127.0.0.1 ${port}
  '';

  idleWatch = pkgs.writeShellScript "linux-builder-idle-watch" ''
    export PATH=${path}
    monitor=$1

    connected() { netstat -anp tcp | grep -q '[.]${port} .*ESTABLISHED'; }

    idle=0
    while :; do
      sleep 60
      if connected; then
        idle=0
        continue
      fi
      idle=$((idle + 1))
      [ "$idle" -ge ${toString idleMinutes} ] || continue

      # From here new connections wait for the next start. Look once more for
      # one that passed the check just before.
      touch ${stoppingFile}
      sleep 2
      connected || break
      rm -f ${stoppingFile}
      idle=0
    done

    echo "linux-builder: idle for ${toString idleMinutes} minutes, shutting down"
    # Looked up now, before the port closes. Only qemu listens on it.
    qemu=$(lsof -nP -t -iTCP:${port} -sTCP:LISTEN)
    # A press of the guest's power button, so its filesystem unmounts cleanly.
    # The sleep holds the connection open: qemu drops a command when the client
    # disconnects right after it.
    { echo system_powerdown; sleep 2; } | nc -U "$monitor" >/dev/null
    for _ in $(seq 1 60); do
      [ -n "$qemu" ] && kill -0 "$qemu" 2>/dev/null || exit 0
      sleep 1
    done
    echo "linux-builder: the guest did not power off, stopping qemu"
    kill "$qemu"
  '';
in
{
  config = lib.mkIf config.nix.linux-builder.enable {
    launchd.daemons.linux-builder = {
      # Runs before nix-darwin's own script, which stays in the foreground
      # until qemu exits. launchd then ends the watcher with the job.
      script = lib.mkBefore ''
        monitor=/var/run/linux-builder-monitor.sock
        rm -f "$monitor" ${readyFile} ${stoppingFile}
        export QEMU_OPTS="-monitor unix:$monitor,server=on,wait=off"
        ${idleWatch} "$monitor" &
      '';
      serviceConfig = {
        KeepAlive = lib.mkForce false;
        RunAtLoad = lib.mkForce false;
        StandardOutPath = log;
        StandardErrorPath = log;
      };
    };

    environment.etc."newsyslog.d/linux-builder.conf".text = ''
      # logfilename             mode count size  when  flags
      ${log} 644  4     2048  *     JN
    '';

    # Adds to the `Host linux-builder` block that nix-darwin writes.
    environment.etc."ssh/ssh_config.d/100-linux-builder.conf".text = lib.mkAfter ''
      # Starts the VM when it is off: nix/darwin/linux-builder.nix
        ProxyCommand ${connect}
    '';
  };
}
