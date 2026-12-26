# howler — Asterisk PBX VM (Proxmox/SeaBIOS, x86_64), VLAN 20 (H-Servers).
# The Polycom VVX 350 registers here as extension 100. Runbook: docs/howler.md.
#
# Phones and the deploy node use the name howler.hogwarts.internal, a static
# A record on the DCs (docs/howler.md, step 3). Joined to hogwarts.internal
# for SSH keys from AD (../../modules/system/ad-member). remus reaches VLAN 20
# through the tailnet subnet router, and the dorm reaches it over Site Magic.
# howler is on the tailnet (tag:phone) only to reach mirror, the voice service
# on dippet: home to dorm is blocked, and Asterisk opens the voice websocket.
# Design: docs/superpowers/specs/2026-12-14-claude-phone-design.md.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The secret can only be made after the first install, because agenix
  # encrypts to the host key and the host key does not exist before then.
  # Until secrets/asterisk-pjsip-auth.age is in git, the host builds without
  # it and no phone can register. Remove this guard once the file is in.
  pjsipAuth = ../../../secrets/asterisk-pjsip-auth.age;
  hasPjsipAuth = builtins.pathExists pjsipAuth;

  # Tailnet addresses (nix/tailnet.json).
  tailnet = import ../../tailnet.nix;
in
{
  imports = [
    ./hardware-configuration.nix
    ./disk-config.nix
    ../../modules/services/asterisk
    ../../modules/system/ad-member
    ../../modules/system/lab-ula
  ];

  # The lab IPv6 ULA (docs/designs/ipv6.md in jaspermayone/infra).
  atelier.labUla = {
    enable = true;
    ipv4 = "10.20.3.70";
  };

  networking = {
    hostName = "howler";
    # Static, not a DHCP reservation like nymphadora: a phone that loses its
    # registrar is a brick, so the address must not depend on a lease.
    # .70 is in the .1-.99 block that the VLAN 20 scope excludes. With no
    # lease the DCs do not register the name: it is a static A record.
    useDHCP = false;
    # 10.20.3.0/24 since the core renumber (2026-12-16, docs/renumber-core.md in jaspermayone/infra).
    interfaces.ens18.ipv4.addresses = [
      {
        address = "10.20.3.70";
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
  };

  time.timeZone = "America/New_York";

  boot.loader.grub.enable = true;
  # The VM is a clone of template 9000, which has no VGA card: its display is
  # the serial port (vga: serial0). Without this the Proxmox console stays
  # blank, and that console is the only way in when the network is wrong.
  # The last console= is the one that gets boot messages and the rescue shell.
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
    extraGroups = [ "wheel" ];
    shell = pkgs.zsh;
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHm7lo7umraewipgQu1Pifmoo/V8jYGDHjBTmt+7SOCe me@jaspermayone.com"
    ];
  };

  programs.zsh.enable = true;
  security.sudo.wheelNeedsPassword = false;

  # After the first deploy, once: sudo realm join -U svc-lnx-join hogwarts.internal
  # Access groups: lnx-howler-users (log in), lnx-howler-admins (log in, sudo).
  # The local jsp key above stays as the way in when the DCs are down.
  castle.adMember.enable = true;

  age.secrets = lib.mkIf hasPjsipAuth {
    asterisk-pjsip-auth = {
      file = pjsipAuth;
      owner = "asterisk";
    };
  };

  atelier.services.asterisk = {
    enable = true;
    pjsipSecretsFile = if hasPjsipAuth then config.age.secrets.asterisk-pjsip-auth.path else null;
    extensions."100" = {
      callerId = "Jasper";
      # The VVX 350's MAC, read from its S/N (Settings > Status > Platform >
      # Phone) on 2026-12-14. Polycom uses the MAC as the serial number.
      polycom = {
        enable = true;
        mac = "64167f6ba714";
        speedDials = [
          {
            name = "Claude";
            number = "7000";
          }
        ];
      };
    };
    # 7000: Claude. Asterisk opens a websocket to mirror on dippet for each
    # call and passes caller and exten as query parameters. The tailnet ACL
    # lets tag:phone reach tag:ci on tcp:8790 only.
    voiceLines.claude = {
      extension = "7000";
      uri = "ws://dippet:8790/call";
    };
    # 800: the calendar briefing. Same mirror endpoint; mirror picks the
    # handler by exten (docs/superpowers/specs/2026-12-14-phone-calendar-
    # briefing-design.md). A separate websocket_client connection, so its v()
    # parameters never share an object with 7000 (#2194, patched anyway).
    voiceLines.calendar = {
      extension = "800";
      uri = "ws://dippet:8790/call";
    };
    # 7099: the development line. Same mirror, run by hand on remus while it
    # is changed, so 7000 on dippet stays stable. The IPv4 address, not the
    # name: MagicDNS can answer with remus's IPv6 address, and mirror and the
    # ACL grant (policy.hujson, host "remus") match the IPv4 path. Nothing
    # answers when remus sleeps or mirror is not running there: the caller
    # hears about 6 s of silence (connect timeout and retries), then the
    # apology. Start it on remus with the same guards as dippet: in
    # ~/dev/projects/mirror-main, MIRROR_HOST=<remus's tailnet IPv4>
    # MIRROR_ALLOWED_PEERS=<howler's tailnet IPv4> plus the mirror-env
    # secret, then `uv run --frozen python -m mirror`.
    voiceLines.dev = {
      extension = "7099";
      uri = "ws://${tailnet.hosts.remus}:8790/call";
    };
    # Provisioning at http://howler.hogwarts.internal/ (docs/howler.md, step 5).
    polycom = {
      enable = true;
      sipServer = "howler.hogwarts.internal";
    };
  };

  # Join once by hand after the deploy: sudo tailscale up --advertise-tags=tag:phone
  services.tailscale.enable = true;

  services.qemuGuest.enable = true;

  environment.systemPackages = with pkgs; [
    curl
    git
    htop
    sngrep # live SIP ladder view, the fastest way to see why a phone will not register
    tcpdump
  ];

  system.stateVersion = "26.05";
}
