# winky — wrapvm agent desktop VM (Proxmox/SeaBIOS, x86_64), VLAN 20.
# Winky the house-elf: does the work, and someone watches. wrapvm is a Linux
# desktop with a shared Chrome that agents drive while you watch in the voxl
# viewer. Runbook: docs/winky.md.
#
# Its own VM, not hedwig and not a Mac: the image is linux/amd64 only (Google
# Chrome has no Linux arm64 build), and an agent-driven browser on the open
# internet must not share a host with Executor's stored credentials.
#
# Tailnet only: the viewer is https://winky.wildebeest-stargazer.ts.net
# (tailscale serve). The container itself reaches the public internet only;
# the wrapvm module drops its traffic to the LAN, the tailnet and the host.
#
# TODO: import ../../modules/system/ad-member and set castle.adMember.enable
# once the howler work (which adds that module and provision-nixos.yml) is
# on main. Until then the local jsp key is the only way in.
{
  pkgs,
  ...
}:
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/system/lab-ula
    ./disk-config.nix
    ../../modules/services/wrapvm
  ];

  # The lab IPv6 ULA (docs/designs/ipv6.md in jaspermayone/infra).
  atelier.labUla = {
    enable = true;
    ipv4 = "10.20.3.72";
  };

  networking = {
    hostName = "winky";
    # Static, like howler: .72 is in the .1-.99 block that the VLAN 20 scope
    # excludes, so the name is a static A record on the DCs.
    useDHCP = false;
    # 10.20.3.0/24 since the core renumber (2026-12-16, docs/renumber-core.md in jaspermayone/infra).
    interfaces.ens18.ipv4.addresses = [
      {
        address = "10.20.3.72";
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
    # Default on. The viewer is published on loopback only, and the wrapvm
    # module adds its own egress table on top of this.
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
    extraGroups = [ "wheel" ];
    shell = pkgs.zsh;
    openssh.authorizedKeys.keys = import ../jsp-authorized-keys.nix;
  };

  programs.zsh.enable = true;
  security.sudo.wheelNeedsPassword = false;

  # Join once by hand after the install: sudo tailscale up --advertise-tags=tag:app
  # tag:app is already in the grant from your own devices, so no ACL change.
  services.tailscale.enable = true;

  atelier.services.wrapvm = {
    enable = true;
    viewerHost = "winky.wildebeest-stargazer.ts.net";
  };

  services.qemuGuest.enable = true;

  environment.systemPackages = with pkgs; [
    curl
    git
    htop
    jq
  ];

  system.stateVersion = "26.05";
}
