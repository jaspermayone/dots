# hedwig — Executor VM (Proxmox/SeaBIOS, x86_64), VLAN 20 (H-Servers).
# Hedwig carries the post between Harry and everyone else. Executor is the
# one MCP endpoint that carries agent calls to every connected account.
# (Not "floo": that name is the n8n VM, VMID 152, 10.100.20.126.) Runbook:
# docs/hedwig.md.
#
# Tailnet only, on purpose: Executor holds the credentials for every account
# it connects, so nothing public routes to it. Clients use
# https://hedwig.wildebeest-stargazer.ts.net (tailscale serve). A public route
# through alastor's Traefik is possible later, like Quilt on batting.
#
# Not on alastor: alastor has ~10G of 11G in use, sits in swap and fronts
# production, and Executor runs up to 64 app isolates of 256 MB each.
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
    ./disk-config.nix
    ../../modules/services/executor
  ];

  networking = {
    hostName = "hedwig";
    # Static, like howler: .71 is in the .1-.99 block that the VLAN 20 scope
    # excludes, so the name is a static A record on the DCs.
    useDHCP = false;
    interfaces.ens18.ipv4.addresses = [
      {
        address = "10.100.20.71";
        prefixLength = 24;
      }
    ];
    defaultGateway = "10.100.20.1";
    # prongs and padfoot, the hogwarts DCs.
    nameservers = [
      "10.100.20.10"
      "10.100.20.11"
    ];
    search = [ "hogwarts.internal" ];
    # Default on. Executor is published on loopback only, and the executor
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
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHm7lo7umraewipgQu1Pifmoo/V8jYGDHjBTmt+7SOCe me@jaspermayone.com"
    ];
  };

  programs.zsh.enable = true;
  security.sudo.wheelNeedsPassword = false;

  # Join once by hand after the install: sudo tailscale up --advertise-tags=tag:app
  # tag:app is already in the grant from your own devices, so no ACL change.
  services.tailscale.enable = true;

  atelier.services.executor = {
    enable = true;
    publicUrl = "https://hedwig.wildebeest-stargazer.ts.net";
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
