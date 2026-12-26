# Quickshell: jsp's own QML shell, the long-term replacement for waybar,
# mako and the launcher. The QML lives in configs/quickshell in this repo.
#
# Two files, on purpose:
#   ~/.config/quickshell             -> the repo checkout, out of the store, so
#                                       edits reload live (Quickshell watches
#                                       its config). No rebuild per change.
#   ~/.config/quickshell-theme/colors.json
#                                    -> written by home-manager from the
#                                       Stylix palette. A new wallpaper or
#                                       scheme re-themes the shell on rebuild.
#
# Stylix has no Quickshell target, so this file is the bridge.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.jsp.quickshell;

  # config.lib.stylix exists only when the Stylix home-manager module is
  # loaded (nix/hosts/luna/theme.nix, through autoImport).
  stylix = config.lib.stylix or null;

  palette =
    if stylix == null then
      { }
    else
      lib.genAttrs (map (n: "base0${n}") [
        "0"
        "1"
        "2"
        "3"
        "4"
        "5"
        "6"
        "7"
        "8"
        "9"
        "A"
        "B"
        "C"
        "D"
        "E"
        "F"
      ]) (name: stylix.colors.withHashtag.${name});

  fonts = lib.optionalAttrs (config ? stylix.fonts) {
    fontSans = config.stylix.fonts.sansSerif.name;
    fontMono = config.stylix.fonts.monospace.name;
    fontSize = config.stylix.fonts.sizes.desktop;
  };
in
{
  options.jsp.quickshell = {
    enable = lib.mkEnableOption "Quickshell with the repo's QML config";

    checkout = lib.mkOption {
      type = lib.types.str;
      default = "${config.home.homeDirectory}/dev/dots";
      description = "Path of the infra checkout on this machine. The QML is linked from <checkout>/configs/quickshell.";
    };
  };

  config = lib.mkIf cfg.enable {
    programs.quickshell = {
      enable = true;
      # A systemd user service only once the bar is Quickshell's. Until then,
      # start it by hand with `qs` next to waybar.
      systemd = {
        enable = config.jsp.desktop.bar or "" == "quickshell";
        target = "hyprland-session.target";
      };
    };

    xdg.configFile."quickshell".source =
      config.lib.file.mkOutOfStoreSymlink "${cfg.checkout}/configs/quickshell";

    xdg.configFile."quickshell-theme/colors.json".text = builtins.toJSON (palette // fonts);
  };
}
