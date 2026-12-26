# Graphical desktop, system side: the Hyprland session with its portals, a
# KDE Plasma 6 fallback session, SDDM, audio, Bluetooth and fonts.
#
# Only hosts that set castle.desktop.enable get any of it, so no server pulls
# in a compositor. The per-user half (Hyprland settings, bar, launcher,
# notifications) is ../../home/desktop.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.castle.desktop;
in
{
  options.castle.desktop = {
    enable = lib.mkEnableOption "the Hyprland desktop with a Plasma 6 fallback session";
  };

  config = lib.mkIf cfg.enable {
    # Hyprland at the system level: the session file, xdg-desktop-portal-hyprland
    # and the polkit/dconf bits. Its settings live in home-manager.
    programs.hyprland.enable = true;

    # Plasma 6 as the second session in the SDDM menu.
    services.desktopManager.plasma6.enable = true;
    # The fallback session needs Plasma itself, not the KDE app suite: every
    # app it installs also shows up in the Hyprland launcher (fuzzel lists
    # every .desktop file it finds). Dropping them at the source beats hiding
    # them, and each one here is replaced by something already installed.
    # okular stays: it is the handler for application/pdf and image/png.
    # kwrite has no attribute of its own; the kate package ships it.
    environment.plasma6.excludePackages = with pkgs.kdePackages; [
      elisa
      khelpcenter

      ark # Nautilus opens archives
      dolphin # Nautilus is the inode/directory handler
      gwenview # okular shows images
      kate # VS Code and vim
      konsole # Ghostty, which does not need Hyprland
      discover
      drkonqi
      kinfocenter
      kmenuedit
      kwalletmanager
      plasma-systemmonitor
      qrca
      spectacle # the Print key runs grimblast
    ];

    # excludePackages and the hidden .desktop entry in ../../home/desktop only
    # take drkonqi out of the launcher. They do not touch its systemd units:
    # drkonqi arrives with plasma-workspace, and its coredump hook is linked
    # into systemd-coredump@.service.wants, so every coredump on the host still
    # started a drkonqi processor.
    #
    # That hook is a crash amplifier. On 2026-11-29 the user manager was left
    # holding a stale WAYLAND_DISPLAY (wayland-2, from nested Hyprland instances
    # that an agent session left behind), so drkonqi-coredump-launcher could not
    # reach a display and aborted in Qt. Aborting wrote a coredump, which started
    # another processor, which aborted again: one crashing service became 31k
    # coredumps and 4.1 GB in /var/lib/systemd/coredump, load average 21, and a
    # user D-Bus too starved to answer, which is what broke `nrs` activation.
    #
    # Masking the template kills the chain at its root. Nothing is lost: the
    # crash GUI was already unreachable from the launcher, and masking only the
    # drkonqi hook leaves systemd-coredump itself untouched, so crashes are
    # still collected and `coredumpctl` still works.
    # mkForce because the unit arrives through systemd.packages, which declares
    # it enabled at normal priority.
    systemd.units."drkonqi-coredump-processor@.service".enable = lib.mkForce false;

    # A backstop for any future crash loop, drkonqi or not. The default MaxUse
    # is 10% of the filesystem, which on luna's 326 GB root is ~32 GB of cores
    # before systemd trims anything.
    systemd.coredump.settings.Coredump = {
      MaxUse = "1G";
      KeepFree = "10G";
    };

    services.displayManager = {
      sddm = {
        enable = true;
        wayland.enable = true;
      };
      defaultSession = "hyprland";
    };

    # Tells apps with PrefersNonDefaultGPU=true which GPU to use. GNOME and
    # Plasma read it, and so does any launcher that honors the key.
    services.switcherooControl.enable = true;

    # Audio.
    services.pulseaudio.enable = false;
    security.rtkit.enable = true;
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
      wireplumber.enable = true;

      # CD-rate material (44.1 kHz: Spotify, most local files) is resampled
      # on every play, and on luna it has to be. The usual fix is
      # default.clock.allowed-rates, which lets the graph follow the stream,
      # but the SOF DSP runs one rate: `aplay -D hw:0,0 --dump-hw-params`
      # reports `RATE: 48000` with no range, and the sink advertises a single
      # rate. Allowing 44100 only moves the conversion, and in testing on
      # 2026-11-24 it suspended the sink outright.
      #
      # So the resampler quality is the real lever here: 10 instead of the
      # default 4 (the range is 0 to 14). Do not add allowed-rates back
      # without re-reading the hardware; a future SOF topology could change
      # it.
      extraConfig.pipewire."10-sample-rates".context.properties = {
        "default.clock.rate" = 48000;
        "resample.quality" = 10;
      };

      # The server property above covers the graph's own conversions. A
      # stream carries its resampler with it, so the clients need it too.
      # There is no client-rt entry: client-rt.conf was removed upstream, and
      # the NixOS option now refuses it.
      extraConfig.client."10-resample-quality".stream.properties."resample.quality" = 10;
      extraConfig.pipewire-pulse."10-resample-quality".stream.properties."resample.quality" = 10;
    };

    hardware.bluetooth = {
      enable = true;
      powerOnBoot = true;
    };
    # blueman-applet in the Hyprland session; Plasma has its own.
    services.blueman.enable = true;

    # swayosd (the volume and brightness meter in ../../home/desktop) sets
    # the backlight itself. Its udev rule makes the brightness file writable
    # by the video group; without it the brightness keys do nothing.
    services.udev.packages = [ pkgs.swayosd ];

    # hyprlock checks the password through PAM.
    security.pam.services.hyprlock = { };

    # espanso, the text expander. Its Wayland build reads keystrokes from
    # /dev/input, because no Wayland protocol gives a client the global key
    # events it needs. espanso's own docs say to add your user to the `input`
    # group for that. Do not: that gives every process running as you read
    # access to every keyboard and mouse, which is a keylogger for anything
    # you install. services.espanso puts cap_dac_override on a root-owned
    # wrapper and starts the daemon through it, so one binary holds the
    # access and the user account holds none.
    services.espanso = {
      enable = true;
      package = pkgs.espanso-wayland;
    };

    # Fonts. Stylix (on the hosts that use it) picks from these.
    fonts = {
      enableDefaultPackages = true;
      packages = with pkgs; [
        inter
        noto-fonts
        noto-fonts-cjk-sans
        noto-fonts-color-emoji
        nerd-fonts.jetbrains-mono
        nerd-fonts.symbols-only
      ];
    };

    services.printing.enable = true;
    services.gvfs.enable = true;
    services.udisks2.enable = true;

    environment.sessionVariables = {
      # Electron and Chromium apps on Wayland natively.
      NIXOS_OZONE_WL = "1";
    };
  };
}
