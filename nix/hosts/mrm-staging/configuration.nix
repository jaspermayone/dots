# mrm-staging — MentorDb staging VM (Proxmox/SeaBIOS, x86_64)
# Accessible at sandbox.madrivermentoring.com via alastor → Traefik → Tailscale.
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
    hostName = "mrm-staging";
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
    # These MUST change in the same rebuild as the VLAN 20 -> VLAN 80 move.
    # The previous value was 10.100.20.10, a hogwarts DC, which after the
    # move sits across the zone firewall. Left in place the host would come
    # up on VLAN 80 with no resolution at all and no way in except the
    # Proxmox console.
    #
    # This host is the rehearsal for the prod move, so it is the one that
    # proves the firewall path. Verify from the host, not from a DC:
    #   dig @10.100.80.10 ghcr.io
    # It is intra-zone within SF Infra so it should already pass.
    # The SF renumber (2026-12-17) moved this host to 10.80.3.171 (SF-Priv-3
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

    # --accept-dns=false, because MagicDNS leaves this host with no working
    # resolver at all. Tailscale takes ownership of /etc/resolv.conf and puts
    # only 100.100.100.100 in it, but the tailnet has no global nameservers
    # configured, so `tailscale dns status` reports "no resolvers configured"
    # and public names stop resolving entirely. Verified on the host
    # 2026-08-26: getent hosts ghcr.io returned nothing, and docker pull timed
    # out — which takes the service down on restart, since ExecStartPre stops
    # the old container before the pull.
    #
    # Declining Tailscale's DNS hands resolv.conf back to the nameservers
    # declared above (the SF DCs, 10.100.80.10/.11). Those resolve the internal
    # zones AND forward external names, so nothing is lost. Verified from this
    # host on 2026-08-26: both answer for ghcr.io and github.com.
    #
    # The cost is MagicDNS: *.ts.net names no longer resolve here, so reach
    # tailnet peers by IP. Nothing on this host used them.
    #
    # extraSetFlags, NOT extraUpFlags — same reason as alastor: extraUpFlags is
    # applied by tailscaled-autoconnect, which does nothing once a node is
    # already authenticated, and this one has been logged in since it was built.
    extraSetFlags = [ "--accept-dns=false" ];
  };

  # ── agenix secrets ───────────────────────────────────────────────────────────
  # After first boot: get the host key with `ssh-keyscan mrm-staging`,
  # add it to secrets/secrets.nix, then create mentordb-staging-env.age.
  # Post-quantum age identity, made on first activation (see
  # ../../modules/system/age-identity). The module sets age.identityPaths: the
  # PQ key, plus the SSH ed25519 host key until every secret has post-quantum
  # recipients only (castle.ageIdentity.keepSshIdentities).
  castle.ageIdentity.enable = true;
  age.secrets.mentordb-staging-env = {
    file = ../../../secrets/mentordb-staging-env.age;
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
    file = ../../../secrets/restic-repo-mrm-staging.age;
    mode = "400";
  };
  age.secrets.restic-password = {
    file = ../../../secrets/restic-password.age;
    mode = "400";
  };

  # ── MentorDb ─────────────────────────────────────────────────────────────────
  services.mentordb = {
    enable = true;
    image = "ghcr.io/singlefeather/mentordb:main";
    publicHostname = "sandbox.madrivermentoring.com";
    port = 3000;
    environmentFile = config.age.secrets.mentordb-staging-env.path;
  };

  # ── Backups ──────────────────────────────────────────────────────────────────
  # Same shape as mrm-prod. Snapshots are tagged host:mrm-staging, and the
  # prune job groups by host, so staging retention never touches production's.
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
