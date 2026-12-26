# mrm-prod — MentorDb production VM (Proxmox/SeaBIOS, x86_64)
# Accessible at madrivermentoring.com via alastor → Traefik → Tailscale.
{
  config,
  pkgs,
  ...
}:
{
  imports = [
    ./hardware-configuration.nix
    ./disk-config.nix
    ../../modules/system/age-identity
    ../../modules/services/mentordb
    ../../modules/services/restic
  ];

  networking = {
    hostName = "mrm-prod";
    useDHCP = false;
    interfaces.ens18.useDHCP = true;
    dhcpcd.wait = "background";
    dhcpcd.extraConfig = ''
      nooption domain_name_servers, domain_search
      clientid
    '';
    # VLAN 80 (singlefeather). peregrine and gyrfalcon, the SF DCs.
    #
    # The DCs rather than the SF Technitium pair (merlin 10.100.80.53, hobby
    # .54). The DCs are strictly more capable: authoritative for the internal
    # zones AND they forward external names to that same resolver pair, so
    # nothing is lost. The resolvers are standalone and non-domain-joined, so
    # they NXDOMAIN on *.internal — a silent gap if this host ever does need
    # an internal name. This also matches every other domain-adjacent host in
    # the estate.
    #
    # Moved to VLAN 80 on 2026-08-27: the VM's net0 went from
    # bridge=vmbr0,tag=20 to bridge=sfpriv, which is bridged to vmbr0.80 and
    # is what mrm-staging already sits on. The host picked up 10.100.80.170.
    #
    # The old hogwarts DC at 10.100.20.10 is across the zone firewall from
    # here and must NOT be listed: it was left in the resolver list during the
    # move as a belt-and-braces fallback, and because it silently blackholes
    # rather than refusing, every lookup waited 25 SECONDS for it to time out
    # before falling through. Verified from the host after removing it:
    # 25.062s -> 0.008s.
    # The SF renumber (2026-12-17) moved this host to 10.80.3.170 (SF-Priv-3
    # reservation, DHCP) and the DCs to 10.80.3.10/.11.
    nameservers = [
      "10.80.3.10"
      "10.80.3.11"
    ];
    search = [ "singlefeather.internal" ];
  };

  time.timeZone = "America/New_York";

  boot.loader.grub.enable = true;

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

  nixpkgs.config.allowUnfree = true;
  programs.zsh.enable = true;
  security.sudo.wheelNeedsPassword = false;

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [
      "root"
      "jsp"
    ];
  };
  nix.optimise.automatic = true;

  # ── QEMU guest agent ─────────────────────────────────────────────────────────
  services.qemuGuest.enable = true;

  # ── Tailscale ────────────────────────────────────────────────────────────────
  services.tailscale = {
    enable = true;

    # --accept-dns=false for the same reason as mrm-staging: MagicDNS takes
    # /etc/resolv.conf and the tailnet has no global nameservers, so the host
    # is left with a resolver that has nothing to forward to.
    #
    # This host had been resolving anyway, through a MagicDNS fallback whose
    # behaviour was never explained — which is precisely why it was turned off
    # before moving the VLAN underneath it. DNS now comes deterministically
    # from the nameservers declared above.
    #
    # The cost is MagicDNS: *.ts.net names no longer resolve here, so reach
    # tailnet peers by IP. Nothing on this host used them.
    #
    # extraSetFlags, NOT extraUpFlags — extraUpFlags only runs via
    # tailscaled-autoconnect, which does nothing on an already-authenticated
    # node.
    extraSetFlags = [ "--accept-dns=false" ];
  };

  # ── agenix secrets ───────────────────────────────────────────────────────────
  # After first boot: get the host key with `ssh-keyscan mrm-prod`,
  # add it to secrets/secrets.nix, then create mentordb-prod-env.age.
  # Post-quantum age identity, made on first activation (see
  # ../../modules/system/age-identity). The module sets age.identityPaths: the
  # PQ key, plus the SSH ed25519 host key until every secret has post-quantum
  # recipients only (castle.ageIdentity.keepSshIdentities).
  castle.ageIdentity.enable = true;
  age.secrets.mentordb-prod-env = {
    file = ../../../secrets/mentordb-prod-env.age;
    mode = "400";
  };

  # Restic backup credentials. env holds the B2 application key
  # (B2_ACCOUNT_ID / B2_ACCOUNT_KEY), repo holds the b2:bucket:path URL, and
  # password holds the repository encryption password. All three are read by
  # systemd as root, so no owner is needed.
  #
  # env and password are shared with the other backed-up hosts; the repo URL is
  # per host, so each host prunes its own repository and never blocks another.
  age.secrets.restic-env = {
    file = ../../../secrets/restic-env.age;
    mode = "400";
  };
  age.secrets.restic-repo = {
    file = ../../../secrets/restic-repo-mrm-prod.age;
    mode = "400";
  };
  age.secrets.restic-password = {
    file = ../../../secrets/restic-password.age;
    mode = "400";
  };

  # ── MentorDb ─────────────────────────────────────────────────────────────────
  services.mentordb = {
    enable = true;
    image = "ghcr.io/singlefeather/mentordb:latest";
    publicHostname = "madrivermentoring.com";
    port = 3000;
    environmentFile = config.age.secrets.mentordb-prod-env.path;
    gaMeasurementId = "G-5BS1V5CE7L";
  };

  # ── Backups ──────────────────────────────────────────────────────────────────
  # A pg_dumpall covers all four MentorDb databases (mentordb, _cache, _queue,
  # _cable), because they all live in the system cluster. The /var/lib job
  # picks up the mentordb-storage docker volume, which holds Rails uploads.
  castle.backup = {
    enable = true;
    machine.enable = true;
  };

  environment.systemPackages = with pkgs; [
    wget
    curl
    git
    htop
    jq
  ];

  system.stateVersion = "25.11";
}
