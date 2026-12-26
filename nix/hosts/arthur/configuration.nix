# arthur — phish.directory production (Proxmox/SeaBIOS, x86_64), VLAN 20.
# Arthur Weasley ran the Office for the Detection and Confiscation of
# Counterfeit Defensive Spells and Protective Objects: he found the fakes.
# phish.directory finds fake sites. Runbook: docs/arthur.md.
#
# phish.directory ran on dippet behind a Cloudflare tunnel until dippet was
# reset. Its own VM, not alastor or dippet (Jasper's choice, 2026-12-18):
# alastor has about 10 of its 11 GB in use and fronts production, and dippet
# is the agent box.
#
# Public at https://phish.directory through alastor's Traefik, over the
# tailnet to ports 3000 and 3002 (the two web slots of
# nix/modules/services/phish-directory). tag:ingress -> tag:app already
# allows both, so that needs no tailnet policy change.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Wired only once the file exists and git tracks it. The first deploy makes
  # the host's age key, and only then can a secret be encrypted to it
  # (docs/arthur.md).
  envFile = ../../../secrets/phish-directory-env.age;
  hasEnv = builtins.pathExists envFile;

  # The image of the first start, pinned to a commit of phishdirectory/core
  # that the Publish image workflow pushed (docs/arthur.md, step 6). The
  # module refuses this placeholder. After the first start, deploys set the
  # image, and this value no longer matters.
  firstImageSha = "3f4636124a9d0adf0da7de77ab32ff52c61616c9";

  # arthur's own backup secrets: a B2 key that reaches arthur's repository
  # only, its own repository URL and its own restic password. Not the shared
  # restic-env.age and restic-password.age: arthur is public and renders
  # untrusted pages, so it must not hold a key that opens every host's backup.
  # The backup turns on when all three exist (docs/arthur.md, step 5).
  resticFiles = {
    restic-env = ../../../secrets/restic-env-arthur.age;
    restic-repo = ../../../secrets/restic-repo-arthur.age;
    restic-password = ../../../secrets/restic-password-arthur.age;
  };
  hasBackup = lib.all builtins.pathExists (lib.attrValues resticFiles);
in
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/system/lab-ula
    ./disk-config.nix
    ../../modules/system/age-identity
    ../../modules/services/phish-directory
    ../../modules/services/restic
  ];

  # The lab IPv6 ULA (docs/designs/ipv6.md in jaspermayone/infra).
  atelier.labUla = {
    enable = true;
    ipv4 = "10.20.3.74";
  };

  networking = {
    hostName = "arthur";
    # Static, like hedwig, winky and rosmerta: .74 is in the .1-.99 block
    # that the VLAN 20 scope excludes, so the name is a static A record on
    # the DCs. Not checked against the network: see docs/arthur.md.
    useDHCP = false;
    interfaces.ens18.ipv4.addresses = [
      {
        address = "10.20.3.74";
        prefixLength = 24;
      }
    ];
    defaultGateway = "10.20.3.1";
    # prongs and padfoot, the hogwarts DCs.
    nameservers = [
      "10.20.3.10"
      "10.20.3.11"
    ];
    search = [ "hogwarts.internal" ];
    firewall.enable = true;
  };

  time.timeZone = "America/New_York";

  boot.loader.grub.enable = true;
  # Template 9000 has no VGA card: the Proxmox console is the serial port.
  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0,115200n8"
  ];

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  users.users.jsp = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "docker"
    ];
    shell = pkgs.zsh;
    openssh.authorizedKeys.keys = import ../jsp-authorized-keys.nix;
  };

  programs.zsh.enable = true;
  security.sudo.wheelNeedsPassword = false;

  # Join once by hand after the install:
  #   sudo tailscale up --advertise-tags=tag:app,tag:phish-directory
  # tag:phish-directory is what the CI deploy grant in
  # the tailnet policy (jaspermayone/infra) reaches (tcp:22 only).
  services.tailscale.enable = true;

  # PQ age identity for agenix (../../modules/system/age-identity).
  castle.ageIdentity.enable = true;

  age.secrets =
    lib.optionalAttrs hasEnv {
      phish-directory-env.file = envFile;
    }
    // lib.optionalAttrs hasBackup (
      lib.mapAttrs (_: file: {
        inherit file;
        mode = "400";
      }) resticFiles
    );

  warnings =
    lib.optional (!hasEnv)
      "arthur: secrets/phish-directory-env.age is missing or not tracked by git, so phish.directory is off."
    ++
      lib.optional (!hasBackup)
        "arthur: secrets/restic-{env,repo,password}-arthur.age are not all there, so arthur has no backup.";

  atelier.services.phish-directory = lib.mkIf hasEnv {
    enable = true;
    image = "ghcr.io/phishdirectory/core:${firstImageSha}";
    environmentFile = config.age.secrets.phish-directory-env.path;
    # The public key of the PHISH_DIRECTORY_DEPLOY_KEY secret in
    # phishdirectory/core (docs/arthur.md, step 12). Empty: no deploy user,
    # and the CI deploy step fails at ssh.
    deployAuthorizedKeys = [ ];
  };

  # The guest builds its own system (remoteBuild in flake.nix). 4 GB with two
  # web slots and PostgreSQL running leaves little for a build, so give it
  # swap, like rosmerta. Not under /var/lib: the nightly restic job backs up
  # all of /var/lib, and swap can hold secrets from memory.
  swapDevices = [
    {
      device = "/swapfile";
      size = 2048;
    }
  ];

  # /var/lib as one job: the Active Storage files and the nightly pg_dump in
  # /var/lib/phish-directory/dumps. The Docker image store is excluded by the
  # module. The live data directory is excluded here: a copy taken while
  # PostgreSQL runs is not consistent, and it is 4 GB that every restore
  # replaces with the dump anyway.
  castle.backup = lib.mkIf hasBackup {
    enable = true;
    machine.enable = true;
    machine.extraExclude = [
      "/var/lib/phish-directory/db"
      # A dump that is still being written.
      "/var/lib/phish-directory/dumps/.*.tmp"
    ];
  };

  # The dump is the only copy of the database in the snapshot. When both
  # timers fire at once (Persistent, after the host was down at night), the
  # backup waits for a dump that is running. It does not wait for a retry
  # that is still pending; that night's snapshot then has the older dumps.
  systemd.services.restic-backups-varlib.after = lib.mkIf hasBackup [
    "phish-directory-db-dump.service"
  ];

  services.qemuGuest.enable = true;

  environment.systemPackages = with pkgs; [
    curl
    git
    htop
    jq
    restic
    zstd
  ];

  system.stateVersion = "26.05";
}
