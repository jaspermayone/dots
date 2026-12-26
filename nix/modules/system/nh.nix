# nh - Nix CLI helper, and the weekly garbage collection it drives.
#
# This is a NixOS system module. It is imported by both mkNixos and
# mkNixosServer in flake.nix, so the headless hosts get it too. It holds the
# parts that are the same everywhere; each host sets its own
# `programs.nh.flake`.
#
# nix-darwin 26.05 has no programs.nh module, so the Macs use the built-in
# nix.gc launchd job in ../../darwin/default.nix instead.
#
# `nh clean all` runs as root, so it trims the system profile as well as the
# per-user profiles. The user-level programs.nh in ../../home/default.nix only
# adds the CLI and NH_FLAKE on the Macs.
{ ... }:

{
  programs.nh = {
    enable = true;

    clean = {
      enable = true;

      # Sunday 04:00, away from the weekday deploy window. The former default
      # was Monday 00:00.
      dates = "Sun *-*-* 04:00:00";

      # Keep the last 3 generations and everything from the last 4 days, so a
      # rollback stays available after a bad deploy.
      extraArgs = "--keep 3 --keep-since 4d";
    };
  };

  # Store collection is IO heavy. alastor serves production on 2 cores, so the
  # job only gets the CPU and IO the services do not use.
  systemd.services.nh-clean.serviceConfig = {
    CPUSchedulingPolicy = "idle";
    IOSchedulingClass = "idle";
  };

  # The hosts share one Nix cache and one Tailscale link. Spread the runs.
  systemd.timers.nh-clean.timerConfig.RandomizedDelaySec = "30m";

  # `programs.nh.flake` is the private dots repo over git+ssh, and `nh os
  # switch` fetches it as jsp, not root. jsp gets its own read-only deploy key
  # on jaspermayone/dots, used for github.com only and only by jsp. It is not
  # the host key: that key is root-only, and it is this host's agenix identity.
  # The key is per-host state, not in the store. On a new host, as jsp:
  #
  #   ssh-keygen -t ed25519 -N "" -f ~/.ssh/infra_deploy -C "jsp@$(hostname) nh"
  #
  # then, from remus:
  #
  #   ssh <host> cat .ssh/infra_deploy.pub | gh repo deploy-key add - \
  #     -R jaspermayone/dots -t "<host> jsp nh (read-only)"
  #
  # With no key on the host, ssh skips the missing file and `nh os switch`
  # fails on authentication.
  programs.ssh.extraConfig = ''
    Match host github.com localuser jsp
      IdentityFile /home/jsp/.ssh/infra_deploy
      IdentitiesOnly yes
  '';
}
