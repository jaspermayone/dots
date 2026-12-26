# rosmerta — Open WebUI Claude chat for guests (Proxmox/SeaBIOS, x86_64), VLAN 20.
# Madam Rosmerta runs the Three Broomsticks: friends come in and get served.
# Jasper's roommates use Claude here with their own accounts, so they do not
# borrow his claude.ai account. Runbook: docs/rosmerta.md.
#
# Its own VM, not nymphadora or alastor: guests and the MCP servers that
# their chats call stay apart from the internal services, and alastor has no
# memory to spare.
#
# Public at https://chat.hogwarts.dev through alastor's Traefik, over the
# tailnet to port 3000. tag:ingress -> tag:app already allows tcp:3000, so
# the tailnet policy needs no change.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Wired only once the env file exists and git tracks it. The first deploy
  # makes the host's age key, and only then can the secret be encrypted to it
  # (docs/rosmerta.md).
  chatEnvFile = ../../../secrets/open-webui-env.age;
  hasChatEnv = builtins.pathExists chatEnvFile;
in
{
  imports = [
    ./hardware-configuration.nix
    ../../modules/system/lab-ula
    ./disk-config.nix
    ../../modules/system/age-identity
    ../../modules/services/chat
  ];

  # The lab IPv6 ULA (docs/designs/ipv6.md in jaspermayone/infra).
  atelier.labUla = {
    enable = true;
    ipv4 = "10.20.3.73";
  };

  networking = {
    hostName = "rosmerta";
    # Static, like hedwig and winky: .73 is in the .1-.99 block that the
    # VLAN 20 scope excludes, so the name is a static A record on the DCs.
    useDHCP = false;
    # 10.20.3.0/24 since the core renumber (2026-12-16, docs/renumber-core.md in jaspermayone/infra).
    interfaces.ens18.ipv4.addresses = [
      {
        address = "10.20.3.73";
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

  # open-webui has the Open WebUI License in nixpkgs, which is not free.
  nixpkgs.config.allowUnfreePredicate = pkg: lib.getName pkg == "open-webui";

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
  services.tailscale.enable = true;

  # PQ age identity for agenix (../../modules/system/age-identity).
  castle.ageIdentity.enable = true;

  age.secrets = lib.optionalAttrs hasChatEnv {
    open-webui-env.file = chatEnvFile;
  };

  warnings =
    lib.optional (!hasChatEnv)
      "rosmerta: secrets/open-webui-env.age is missing or not tracked by git, so the Open WebUI Claude chat is off.";

  # Sign-in is Authentik only: groups claude-guests and claude-admins. The API
  # key is of a separate Console workspace with its own spend limit.
  atelier.services.chat = lib.mkIf hasChatEnv {
    enable = true;
    hostname = "chat.hogwarts.dev";
    authentikHostname = "a.hogwarts.dev";
    environmentFile = config.age.secrets.open-webui-env.path;
    # The Authentik group of the roommates (users under the "dorm" path), so
    # Open WebUI has a dorm group to share skills and models with.
    syncedGroups = [ "dorm" ];
    # A Linux container for Claude, so that guests get real files: LaTeX to
    # PDF, documents, scripts. Internet only, no LAN or tailnet.
    terminal.enable = true;
    # Sonnet, not Haiku, for documents made in the terminal, such as a LaTeX
    # cheat sheet from a study guide (2026-12-14). It costs more for each
    # message; the Console workspace's spend limit is the cap.
    defaultModel = "claude-sonnet-5-5";
    # Public servers with no credential: documentation and code lookup only.
    mcpServers = [
      {
        id = "context7";
        name = "Context7";
        url = "https://mcp.context7.com/mcp";
        description = "Current documentation and code examples for libraries and frameworks.";
      }
      {
        id = "deepwiki";
        name = "DeepWiki";
        url = "https://mcp.deepwiki.com/mcp";
        description = "Ask questions about public GitHub repositories.";
      }
      {
        id = "mslearn";
        name = "Microsoft Learn";
        url = "https://learn.microsoft.com/api/mcp";
        description = "Search and read Microsoft and Azure documentation.";
      }
    ];
  };

  # The open-webui frontend build (vite) was OOM-killed on 4 GB with no swap
  # on 2026-12-13: the first deploy builds it here, because open-webui is
  # unfree and not in the binary cache. A swap file, and one build at a time.
  # Keep both: every open-webui update builds it again.
  swapDevices = [
    {
      device = "/var/lib/swapfile";
      size = 4096;
    }
  ];
  nix.settings.max-jobs = 1;

  services.qemuGuest.enable = true;

  environment.systemPackages = with pkgs; [
    curl
    git
    htop
    jq
  ];

  system.stateVersion = "26.05";
}
