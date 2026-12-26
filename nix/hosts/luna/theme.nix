# Stylix: the one source of colors and fonts on luna. It themes GRUB, GTK,
# Plasma, Hyprland, hyprlock, waybar, fuzzel, mako and the terminal through
# home-manager (autoImport is on by default). Quickshell has no Stylix target,
# so ../../modules/home/quickshell writes the palette to a file the QML reads.
#
# Wallpaper: Van Gogh, "Green Wheat Fields, Auvers" (1890), National Gallery of
# Art 2013.122.1, the same one remus uses.
#
# Light and dark: Stylix applies one palette per build. The default
# home-manager generation is dark; a home-manager specialisation "light" is
# built beside it. `luna-theme light|dark|toggle` activates one of the two, and
# darkman answers the portal's color-scheme question, so GTK apps and browsers
# follow. SUPER+SHIFT+T and the waybar button toggle by hand. GRUB and SDDM
# stay on the dark palette: they are system-level and switch only on a rebuild.
#
# luna stays dark. darkman makes no transition of its own, because jsp does not
# want light mode: 2026-11-29. Light is one toggle away for the times it helps,
# for example in direct sunlight. services.darkman.settings below says how to
# put sunrise and sunset back.
#
# A rebuild or a boot puts the session into dark, which is now the wanted end
# state. home-manager-jsp.service runs the dark generation's `activate`, and it
# knows nothing about the mode darkman recorded. After a rebuild in light mode,
# toggle twice to get the two back in step. Measured 2026-11-29.
#
# Both palettes come from the wallpaper: with no base16Scheme, Stylix
# generates one, and the polarity picks its light or dark version. Until
# 2026-11-03 luna used the fixed Darkmoss and Sagelight schemes, which did not
# match the wallpaper. To pin a scheme again, set stylix.base16Scheme, for
# example "${pkgs.base16-schemes}/share/themes/darkmoss.yaml".
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  hm = config.home-manager.users.jsp;

  # Lives in the system profile, not in home.packages: it points at the
  # home-manager generation, which would make a cycle from inside it.
  lunaTheme = pkgs.writeShellApplication {
    name = "luna-theme";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
      config.programs.hyprland.package # hyprctl; darkman's PATH lacks it
    ];
    text = ''
      base=${hm.home.activationPackage}
      state="''${XDG_STATE_HOME:-$HOME/.local/state}/luna-theme"

      mode="''${1:-}"
      if [ "$mode" = toggle ]; then
        if [ "$(cat "$state" 2>/dev/null)" = light ]; then mode=dark; else mode=light; fi
      fi

      case "$mode" in
        light) "$base/specialisation/light/activate" ;;
        dark) "$base/activate" ;;
        *)
          echo "usage: luna-theme light|dark|toggle" >&2
          exit 2
          ;;
      esac

      mkdir -p "$(dirname "$state")"
      echo "$mode" >"$state"

      # home-manager reloads Hyprland only when it owns the package, and it
      # does not here (the NixOS module does). Quickshell reads its colors
      # from a symlink that just moved, so restart it if it runs as a service.
      if [ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
        hyprctl reload >/dev/null || true
      fi
      systemctl --user try-restart quickshell.service || true
    '';
  };
in
{
  imports = [ inputs.stylix.nixosModules.stylix ];

  stylix = {
    enable = true;
    image = ./wallpaper.jpg;
    polarity = "dark";

    fonts = {
      sansSerif = {
        package = pkgs.inter;
        name = "Inter";
      };
      serif = {
        package = pkgs.noto-fonts;
        name = "Noto Serif";
      };
      monospace = {
        package = pkgs.nerd-fonts.jetbrains-mono;
        name = "JetBrainsMono Nerd Font";
      };
      emoji = {
        package = pkgs.noto-fonts-color-emoji;
        name = "Noto Color Emoji";
      };
    };

    cursor = {
      package = pkgs.bibata-cursors;
      name = "Bibata-Modern-Classic";
      size = 24;
    };

    # On by default through autoEnable; stated because the boot menu theme
    # is one of the asks. It themes every entry, "docked" included.
    targets.grub.enable = true;
  };

  environment.systemPackages = [ lunaTheme ];

  # The same photo for SDDM and the Plasma lock screen. Both read the
  # AccountsService icon; ~/.face.icon would need SDDM to read jsp's home.
  systemd.tmpfiles.rules = [
    "d /var/lib/AccountsService/icons 0755 root root -"
    "L+ /var/lib/AccountsService/icons/jsp - - - - ${./avatar.jpg}"
  ];

  # No services.geoclue2 block here. darkman was its only caller on luna, and
  # it no longer asks for a location. Plasma still turns geoclue on through
  # mkDefault (nixos/modules/services/desktop-managers/plasma6.nix). Automatic
  # theme switching needs this back: see services.darkman.settings below.

  # darkman answers org.freedesktop.impl.portal.Settings (color-scheme) in
  # the Hyprland session. Plasma has its own portal and is not affected.
  xdg.portal.extraPortals = [ pkgs.darkman ];
  xdg.portal.config.hyprland = {
    default = [
      "hyprland"
      "gtk"
    ];
    "org.freedesktop.impl.portal.Settings" = [ "darkman" ];
  };

  home-manager.users.jsp = {
    # Where the shared home config already picks a theme, Stylix wins on luna.
    programs.bat.config.theme = lib.mkForce "base16-stylix";

    # Plasma sets the Qt platform theme to "kde", and Stylix's qt target only
    # supports "qtct". Plasma owns Qt theming here, and Stylix's kde target
    # still colors Plasma. The Hyprland session runs few Qt apps.
    stylix.targets.qt.enable = false;

    # Home-manager takes the NixOS scheme, which is the dark one generated
    # from the wallpaper, so the light polarity alone left light mode dark.
    # This config's own generated palette uses its own polarity.
    specialisation.light.configuration =
      { config, ... }:
      {
        stylix.polarity = lib.mkForce "light";
        stylix.base16Scheme = lib.mkForce config.stylix.generated.palette;
      };

    services.darkman = {
      enable = true;
      # No location, so darkman makes no automatic transition at all
      # (darkman(1), LOCATION) and the session stays dark until a toggle.
      # Automatic switching has now gone twice for the same reason: the
      # coordinates came out on 2026-11-03 because light at sunrise was too
      # bright, geoclue put automatic switching back on 2026-11-29, and jsp
      # did not want that day's light mode either. It is a preference, not a
      # bug. Treat automatic switching as unwanted, and ask before you add it.
      #
      # darkman still runs, because it owns the toggle, records the mode and
      # answers the portal's color-scheme question.
      #
      # To put sunrise and sunset back: set usegeoclue to true, and restore
      # the services.geoclue2 block and the Boston start-up coordinates that
      # commit 9444b28 added. geoclue, not fixed coordinates, because the
      # laptop moves between Boston and Waitsfield.
      settings = {
        usegeoclue = false;
        portal = true;
      };
      darkModeScripts.stylix = "/run/current-system/sw/bin/luna-theme dark";
      lightModeScripts.stylix = "/run/current-system/sw/bin/luna-theme light";
    };

    wayland.windowManager.hyprland.settings.bind = [ "$mod SHIFT, T, exec, darkman toggle" ];

    # Lock screen: clock, photo and name above the password field, so it
    # looks like the SDDM login. Stylix sets the background and the input
    # field; these widgets add to them. The photo is the GitHub avatar,
    # copied into the repo on 2026-11-03.
    programs.hyprlock.settings =
      let
        c = hm.lib.stylix.colors;
      in
      {
        # White text with a shadow on a blurred, dimmed wallpaper, as on
        # macOS. The text stays white in light mode too: the polarity's dark
        # text was hard to read on the bright parts of the painting.
        background = {
          blur_passes = 3;
          blur_size = 6;
          brightness = 0.6;
        };
        label = [
          {
            text = "$TIME12";
            font_size = 72;
            font_family = hm.stylix.fonts.sansSerif.name;
            color = "rgb(ffffff)";
            shadow_passes = 2;
            shadow_size = 4;
            shadow_color = "rgba(0, 0, 0, 0.6)";
            position = "0, 340";
            halign = "center";
            valign = "center";
          }
          {
            text = "Jasper Mayone";
            font_size = 20;
            font_family = hm.stylix.fonts.sansSerif.name;
            color = "rgb(ffffff)";
            shadow_passes = 2;
            shadow_size = 4;
            shadow_color = "rgba(0, 0, 0, 0.6)";
            position = "0, 75";
            halign = "center";
            valign = "center";
          }
        ];
        image = [
          {
            path = "${./avatar.jpg}";
            size = 150;
            rounding = -1; # a circle
            border_size = 3;
            border_color = "rgb(${c.base0D})";
            position = "0, 185";
            halign = "center";
            valign = "center";
          }
        ];
        # Below the name, not on it. hyprlock's default field is 400x90 px,
        # which looked oversized under a 20 pt name.
        input-field = {
          size = "280, 46";
          outline_thickness = 2;
          position = "0, 0";
          shadow_passes = 2;
        };
      };

    # Bar button for the same toggle. It shows the mode a click would give,
    # not the mode the session is in: the screen colors already say that. A
    # sun means "go light", a moon means "go dark".
    #
    # darkman emits ModeChanged on D-Bus, so the script blocks on gdbus and
    # prints one line per change. There is no `interval`: the poll it replaces
    # woke a shell and a D-Bus client every 5 seconds, about 17,000 times a
    # day, for a value that changes twice. `restart-interval` only covers
    # gdbus exiting, for example when darkman restarts. There is no
    # `tooltip-format` either, because it overrides the tooltip in the JSON
    # (waybar-custom(5)).
    programs.waybar.settings.main = {
      modules-right = lib.mkBefore [ "custom/theme" ];
      "custom/theme" = {
        return-type = "json";
        restart-interval = 5;
        exec = toString (
          pkgs.writeShellScript "waybar-theme" ''
            emit() {
              if [ "$(${pkgs.darkman}/bin/darkman get 2>/dev/null)" = light ]; then
                printf '{"text":"󰖔","class":"light","tooltip":"Light mode. Click for dark."}\n'
              else
                printf '{"text":"󰖨","class":"dark","tooltip":"Dark mode. Click for light."}\n'
              fi
            }

            emit
            ${pkgs.glib.bin}/bin/gdbus monitor --session \
              --dest nl.whynothugo.darkman \
              --object-path /nl/whynothugo/darkman |
              while read -r line; do
                case "$line" in
                  *Changed*) emit ;;
                esac
              done
          ''
        );
        on-click = "${pkgs.darkman}/bin/darkman toggle";
      };
    };

    # The button gets the same padding as its neighbours and a hover fill, so
    # it reads as something to click and not as one more status glyph. Stylix
    # defines base00 to base0F as GTK named colors in the same stylesheet.
    programs.waybar.style = lib.mkAfter ''
      #custom-theme {
        padding: 0 9px;
      }
      #custom-theme:hover {
        background: alpha(@base05, 0.12);
      }
    '';
  };
}
