# Graphical desktop, per-user side: Hyprland and its day-one shell.
#
# Pairs with ../../system/desktop, which provides the session, portals,
# audio and fonts. Only luna imports this (from nix/hosts/luna), so the shared
# nix/home config the servers get stays free of it.
#
# Each shell piece is its own file and its own option, so one can be swapped
# without touching the others. When the Quickshell config grows to cover a
# piece, set that option to "none" (or to "quickshell" for the bar).
{
  config,
  lib,
  pkgs,
  ...
}:

let
  inherit (lib) mkOption types;
in
{
  imports = [
    ./hyprland.nix
    ./bar.nix
    ./calendar.nix
    ./launcher.nix
    ./notifications.nix
    ./idle-lock.nix
  ];

  options.jsp.desktop = {
    enable = lib.mkEnableOption "the Hyprland desktop for jsp";

    bar = mkOption {
      type = types.enum [
        "waybar"
        "quickshell"
        "none"
      ];
      default = "waybar";
      description = "Which program draws the top bar. \"quickshell\" starts quickshell as a user service (../quickshell).";
    };

    launcher = mkOption {
      type = types.enum [
        "fuzzel"
        "none"
      ];
      default = "fuzzel";
      description = "App launcher bound to SUPER+Space.";
    };

    calendar = mkOption {
      type = types.enum [
        "gcalcli"
        "none"
      ];
      default = "none";
      description = ''
        Calendar behind the bar clock. "gcalcli" reads Google Calendar and
        replaces waybar's clock module with one that draws the time, the month
        grid and the agenda (see ./calendar.nix). It needs its OAuth flow run
        once with `gcalcli-init`, and only applies when bar = "waybar".
      '';
    };

    notifications = mkOption {
      type = types.enum [
        "mako"
        "none"
      ];
      default = "mako";
      description = "Notification daemon.";
    };

    monitorScale = mkOption {
      type = types.str;
      default = "auto";
      example = "1.25";
      description = ''
        Scale for the internal panel (eDP-1). "auto" lets Hyprland pick.
        Set it once the panel is known: 1080p wants 1 or 1.25, 4K wants 2 or 2.5.
        Hyprland only accepts scales that divide the mode evenly.
      '';
    };
  };

  config = lib.mkIf config.jsp.desktop.enable {
    # The shared home config sets package = null for the Macs, where Ghostty
    # is an app bundle. luna needs the real package.
    programs.ghostty.package = lib.mkForce pkgs.ghostty;
    # Stylix themes Ghostty through programs.ghostty.settings, so home-manager
    # writes ~/.config/ghostty/config itself. The shared nix/home writes that
    # same file by hand for the Macs; drop it here and carry its split
    # keybindings over (hyper = ctrl+alt+super+shift).
    home.file.".config/ghostty/config".enable = false;
    programs.ghostty.settings.keybind = [
      # Copy and paste with ctrl+c and ctrl+v, as cmd does on the Macs.
      # "performable:" consumes ctrl+c only when a selection exists, so a plain
      # ctrl+c still sends SIGINT. ctrl+shift+c and ctrl+shift+v keep working.
      # The cost: ctrl+v no longer reaches the program, so vim blockwise visual
      # needs ctrl+q and readline quoted-insert needs ctrl+shift+v.
      "performable:ctrl+c=copy_to_clipboard:mixed"
      "ctrl+v=paste_from_clipboard"

      "ctrl+alt+super+shift+w=new_split:up"
      "ctrl+alt+super+shift+s=new_split:down"
      "ctrl+alt+super+shift+a=new_split:left"
      "ctrl+alt+super+shift+d=new_split:right"
      "ctrl+alt+super+shift+up=goto_split:top"
      "ctrl+alt+super+shift+down=goto_split:bottom"
      "ctrl+alt+super+shift+left=goto_split:left"
      "ctrl+alt+super+shift+right=goto_split:right"
    ];

    # fuzzel lists every .desktop file, including the ones that ship with
    # terminal tools and system plumbing. home-manager puts these entries in
    # the user profile, which XDG_DATA_DIRS reads before the system profile,
    # so a NoDisplay copy shadows the real one and the app drops out of the
    # launcher with the package left installed. Keep gvim visible: it is the
    # text/plain handler, and an Exec-less shadow would break that.
    xdg.desktopEntries =
      lib.genAttrs
        [
          "btop"
          "htop"
          "vim"
          "nixos-manual"
          "cups"
          "nvidia-settings"
          "blueman-adapters"

          # Plasma dependencies, so environment.plasma6.excludePackages cannot
          # drop them: they arrive with plasma-workspace, not as the module's own
          # packages. systemsettings stays, because the fallback session needs it;
          # kdesystemsettings is the same program under a second entry.
          "kdesystemsettings"
          "org.kde.drkonqi.coredump.gui"
          "org.kde.kinfocenter"
          "org.kde.kmenuedit"
          "org.kde.kwalletmanager"
          "org.kde.plasma-systemmonitor"
        ]
        (id: {
          name = id;
          noDisplay = true;
        });

    # 1Password's SSH agent on Linux. The shared default is the macOS socket.
    jsp.ssh.hosts."*".identityAgent = lib.mkForce "~/.1password/agent.sock";
    jsp.ssh.hosts."github.com".identityAgent = lib.mkForce "~/.1password/agent.sock";

    # The /shot slash command for Claude Code, beside the `shot` binary below.
    home.file.".claude/commands/shot.md".source = ../../../../configs/claude/commands/shot.md;

    home.packages = with pkgs; [
      # screenshots: grimblast wraps grim + slurp + wl-copy
      grimblast
      grim
      slurp

      # shot: the same capture for an agent, with the path on stdout.
      # scripts/shot stays runnable straight from the repo checkout.
      (writeShellApplication {
        name = "shot";
        runtimeInputs = [
          grim
          slurp
          jq
          coreutils
          findutils
        ];
        text = builtins.readFile ../../../../scripts/shot;
      })

      # hyprlock-check: load a hyprlock config in a nested Hyprland, so a
      # dropped or renamed option shows up before the real lock screen does.
      # Hyprland and hyprlock come from PATH on purpose: the point is to test
      # the ones this session runs, not a second copy from this closure.
      (writeShellApplication {
        name = "hyprlock-check";
        runtimeInputs = [
          grim
          gnused
          gnugrep
          coreutils
        ];
        text = builtins.readFile ../../../../scripts/hyprlock-check;
      })

      wl-clipboard
      cliphist
      brightnessctl
      playerctl
      pavucontrol
      networkmanagerapplet
      hyprpolkitagent
      nautilus
    ];

    # Stylix puts its wallpaper on hyprpaper. With only a base16 scheme there
    # is no image, and Hyprland's background color is the wallpaper.
    services.hyprpaper.enable = lib.attrByPath [ "stylix" "image" ] null config != null;
    services.cliphist.enable = true;
    # No tray icon for these two: the waybar network and bluetooth modules
    # already draw them, and the applets added a second icon each. The
    # programs stay (the modules open nm-connection-editor and
    # blueman-manager on click). Trade-off: nothing pops up to ask for a
    # wifi password, so join a new network in nm-connection-editor or with
    # `nmcli device wifi connect <ssid> --ask`.
    services.network-manager-applet.enable = false;
    services.blueman-applet.enable = false;

    # blueman-applet was also the only Bluetooth agent, and dropping it broke
    # more than a password prompt. bluetoothd asks an agent to authorize a
    # profile for any device that is not Trusted, and with no agent it
    # refuses: on 2026-11-29 the AirPods asked for A2DP, HFP and AVRCP and
    # bluetoothd answered each with "Authentication attempt without agent ...
    # Access denied: org.bluez.Error.Rejected". Nothing could pair either.
    #
    # bt-agent is the agent with no tray icon and no window. It runs in the
    # foreground, which systemd wants; `bluetoothctl --agent` is the other
    # way to do this, but it reads its commands from stdin and a service has
    # none, so it registers the agent and then quits on EOF.
    #
    # NoInputNoOutput means it accepts a pairing request without asking, so
    # the only gate is the adapter's Pairable flag. Keep pairing deliberate:
    # bluetoothd clears Pairable when its discoverable timeout runs out, and
    # blueman-manager sets it while you are actually pairing something.
    systemd.user.services.bt-agent = {
      Unit = {
        Description = "Bluetooth pairing and authorization agent";
        Documentation = "man:bt-agent(1)";
        After = [ "graphical-session.target" ];
        PartOf = [ "graphical-session.target" ];
      };
      Service = {
        Type = "simple";
        ExecStart = "${pkgs.bluez-tools}/bin/bt-agent -c NoInputNoOutput";
        # bluetoothd comes and goes with rfkill and with suspend; the agent
        # registration does not survive that, so always come back.
        Restart = "always";
        RestartSec = 5;
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
    services.playerctld.enable = true;
  };
}
