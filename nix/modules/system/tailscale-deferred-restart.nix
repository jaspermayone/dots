# Keep tailscaled out of the switch, and restart it once deploys are quiet.
#
# A deploy over the tailnet loses its own connection when activation restarts
# tailscaled. deploy-rs then cannot confirm, and magic rollback reverts a good
# deploy. That happened on nymphadora (2026-09-16) and on the mrm hosts; see
# their deploy nodes in flake.nix.
#
# Two limits:
#
# - Magic rollback does not cover a new tailscaled that is broken: it starts
#   after the deploy is confirmed. Keep a second way in to each host (LAN,
#   public SSH or the VM console).
# - The restart runs only when the package changes. After a change to the unit
#   alone (flags, port or environment), restart tailscaled by hand or reboot.
#
# The idea is from taciturnaxolotl/dots
# (modules/nixos/system/tailscale-deferred-restart.nix). Remove this if nixpkgs
# stops restarting tailscaled during a switch.
{
  config,
  lib,
  ...
}:

let
  cfg = config.services.tailscale;
in
{
  config = lib.mkIf cfg.enable {
    systemd.services.tailscaled.restartIfChanged = false;

    # Type=simple (the default), so activation does not wait for the script. A
    # deploy or rollback that changes the package restarts this unit, which
    # also stops a wait that is still running.
    systemd.services.tailscaled-deferred-restart = {
      description = "Restart tailscaled after the deploy, if its package changed";
      wantedBy = [ "multi-user.target" ];
      after = [ "tailscaled.service" ];
      restartTriggers = [ cfg.package ];
      path = [ config.systemd.package ];
      script = ''
        # bin/tailscaled is a wrapper script, so the process runs this file.
        want=${cfg.package}/bin/.tailscaled-wrapped
        is_current() {
          pid=$(systemctl show -p MainPID --value tailscaled.service)
          [ "$(readlink "/proc/$pid/exe" || true)" = "$want" ]
        }

        # The normal case, at boot and after most switches.
        if is_current; then
          exit 0
        fi

        # Wait for 2 minutes in a row with no switch running, so a slow
        # activation can end and deploy-rs can confirm. Read the lock state from
        # /proc/locks: taking the lock, even for a moment, can fail a deploy.
        lock=/run/nixos/switch-to-configuration.lock
        switching() {
          [ -e "$lock" ] && grep -q ":$(stat -c %i "$lock") " /proc/locks
        }
        quiet=0
        while [ "$quiet" -lt 120 ]; do
          sleep 1
          if switching; then
            quiet=0
          else
            quiet=$((quiet + 1))
          fi
        done

        if ! is_current; then
          systemctl restart tailscaled.service
        fi
      '';
    };
  };
}
